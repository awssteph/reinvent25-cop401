# VPC Flow Logs Cost Analysis - Implementation Guide

This guide shows you how to implement a complete VPC Flow Logs cost analysis solution to identify and optimize network-related AWS costs.

## Overview

**What you'll build:**
- VPC with multi-AZ architecture generating cross-AZ and NAT Gateway traffic
- VPC Flow Logs stored in S3 with Parquet format for cost-effective analysis
- Athena queries to analyze network traffic patterns and calculate costs
- Automated traffic generators to simulate real-world scenarios

**Expected outcomes:**
- Identify $500+ annual savings opportunities
- Understand network traffic cost drivers
- Create repeatable cost analysis process

---

## Prerequisites

- AWS CLI configured with appropriate permissions
- S3 bucket for VPC Flow Logs storage
- Basic understanding of VPC networking concepts

---

## Step 1: Deploy the Infrastructure

### 1.1 Create S3 Bucket for Flow Logs
```bash
# Create bucket (replace with your unique name)
BUCKET_NAME="vpc-flow-logs-$(aws sts get-caller-identity --query Account --output text)-$(date +%s)"
aws s3 mb s3://$BUCKET_NAME --region us-east-1
echo "Created bucket: $BUCKET_NAME"
```

### 1.2 Deploy CloudFormation Stack
```bash
# Deploy the infrastructure
aws cloudformation create-stack \
  --stack-name vpc-flow-logs-lab \
  --template-body file://vpc-demo.yaml \
  --capabilities CAPABILITY_IAM \
  --parameters ParameterKey=FlowLogsBucketName,ParameterValue=$BUCKET_NAME \
  --region us-east-1

# Wait for completion (8-10 minutes)
aws cloudformation wait stack-create-complete \
  --stack-name vpc-flow-logs-lab \
  --region us-east-1

echo "Stack deployed successfully!"
```

### 1.3 Verify Deployment
```bash
# Check stack outputs
aws cloudformation describe-stacks \
  --stack-name vpc-flow-logs-lab \
  --query 'Stacks[0].Outputs' \
  --output table

# Verify traffic generators are running
echo "Traffic generators start automatically and generate:"
echo "- AppServer1: 10MB inter-AZ + 10MB NAT traffic every 30 seconds"
echo "- WebServer1: 20MB external downloads every 30 seconds"
echo "- Expected: ~50GB/day total data transfer"
```

---

## Step 2: Set Up Athena for Flow Logs Analysis

### 2.1 Wait for Flow Logs Data
```bash
# Flow logs appear within 5-10 minutes
# Check for data in S3
aws s3 ls s3://$BUCKET_NAME/vpc-flow-logs/ --recursive

# You should see files like:
# vpc-flow-logs/year=2025/month=09/day=26/hour=14/...
```

### 2.2 Create Athena Database and Table
```sql
-- Run in Athena Query Editor
CREATE DATABASE IF NOT EXISTS vpc_flow_logs_db;

CREATE EXTERNAL TABLE IF NOT EXISTS vpc_flow_logs_db.vpc_flow_logs (
  version int,
  account_id string,
  interface_id string,
  srcaddr string,
  dstaddr string,
  srcport int,
  dstport int,
  protocol int,
  packets bigint,
  bytes bigint,
  start_time bigint,
  end_time bigint,
  action string
)
PARTITIONED BY (
  year string,
  month string,
  day string,
  hour string
)
STORED AS PARQUET
LOCATION 's3://YOUR-BUCKET-NAME/vpc-flow-logs/'
TBLPROPERTIES (
  'projection.enabled' = 'true',
  'projection.year.type' = 'integer',
  'projection.year.range' = '2020,2030',
  'projection.month.type' = 'integer',
  'projection.month.range' = '1,12',
  'projection.month.format' = '%02d',
  'projection.day.type' = 'integer',
  'projection.day.range' = '1,31',
  'projection.day.format' = '%02d',
  'projection.hour.type' = 'integer',
  'projection.hour.range' = '0,23',
  'projection.hour.format' = '%02d',
  'storage.location.template' = 's3://YOUR-BUCKET-NAME/vpc-flow-logs/year=${year}/month=${month}/day=${day}/hour=${hour}'
);
```

**Note:** Replace `YOUR-BUCKET-NAME` with your actual bucket name.

---

## Step 3: Cost Analysis Queries

Run these queries in Athena to analyze your network costs:

### 3.1 Top Data Consumers
```sql
-- Identify which source/destination pairs transfer the most data
SELECT 
    srcaddr, 
    dstaddr, 
    ROUND(SUM(bytes)/1024.0/1024.0/1024.0, 2) as gb_transferred,
    ROUND(SUM(bytes)/1024.0/1024.0/1024.0 * 0.02, 2) as estimated_cost_usd
FROM vpc_flow_logs_db.vpc_flow_logs 
WHERE year >= '2025' AND month >= '09' AND day >= '26'
GROUP BY srcaddr, dstaddr 
ORDER BY gb_transferred DESC 
LIMIT 10;
```

**What to look for:**
- High GB transfers between internal IPs (inter-AZ costs)
- Private IPs talking to external IPs (NAT Gateway costs)
- Unexpected traffic patterns

### 3.2 Traffic Pattern Analysis
```sql
-- Categorize traffic by source/destination and calculate costs
SELECT 
    CASE 
        WHEN srcaddr LIKE '10.0.1.%' THEN 'AZ1-Public'
        WHEN srcaddr LIKE '10.0.3.%' THEN 'AZ1-Private'
        WHEN srcaddr LIKE '10.0.2.%' THEN 'AZ2-Public'
        WHEN srcaddr LIKE '10.0.4.%' THEN 'AZ2-Private'
        WHEN srcaddr LIKE '10.0.5.%' THEN 'AZ1-Database'
        WHEN srcaddr LIKE '10.0.6.%' THEN 'AZ2-Database'
        WHEN srcaddr LIKE '52.%' OR srcaddr LIKE '54.%' OR srcaddr LIKE '16.%' THEN 'AWS-Services'
        ELSE 'External-Internet' 
    END as source_location,
    CASE 
        WHEN dstaddr LIKE '10.0.1.%' THEN 'AZ1-Public'
        WHEN dstaddr LIKE '10.0.3.%' THEN 'AZ1-Private'
        WHEN dstaddr LIKE '10.0.2.%' THEN 'AZ2-Public'
        WHEN dstaddr LIKE '10.0.4.%' THEN 'AZ2-Private'
        WHEN dstaddr LIKE '10.0.5.%' THEN 'AZ1-Database'
        WHEN dstaddr LIKE '10.0.6.%' THEN 'AZ2-Database'
        WHEN dstaddr LIKE '52.%' OR dstaddr LIKE '54.%' OR dstaddr LIKE '16.%' THEN 'AWS-Services'
        ELSE 'External-Internet' 
    END as dest_location,
    CASE 
        WHEN srcaddr LIKE '10.0.%' AND dstaddr NOT LIKE '10.0.%' THEN 'NAT-Gateway-Traffic'
        WHEN srcaddr LIKE '10.0.%' AND dstaddr LIKE '10.0.%' THEN 'Internal-VPC-Traffic'
        ELSE 'Inbound-Traffic'
    END as traffic_type,
    ROUND(SUM(bytes)/1024.0/1024.0/1024.0, 2) as gb_transferred,
    ROUND(SUM(CASE WHEN srcaddr LIKE '10.0.%' AND dstaddr NOT LIKE '10.0.%' THEN bytes ELSE 0 END)/1024.0/1024.0/1024.0 * 0.045, 2) as nat_gateway_cost_usd,
    ROUND(SUM(CASE WHEN srcaddr LIKE '10.0.%' AND dstaddr LIKE '10.0.%' THEN bytes ELSE 0 END)/1024.0/1024.0/1024.0 * 0.02, 2) as inter_az_cost_usd
FROM vpc_flow_logs_db.vpc_flow_logs 
WHERE year >= '2025' AND month >= '09' AND day >= '26'
GROUP BY 1, 2, 3
ORDER BY gb_transferred DESC;
```

**Key insights:**
- **NAT Gateway Traffic**: $0.045/GB processing fee
- **Inter-AZ Traffic**: $0.02/GB transfer fee  
- **External Internet**: $0.09/GB egress fee

### 3.3 NAT Gateway Cost Analysis
```sql
-- Identify which private instances are generating NAT Gateway costs
SELECT 
    srcaddr as private_instance,
    dstaddr as final_destination,
    dstport,
    CASE 
        WHEN dstaddr LIKE 'httpbin.org%' OR dstaddr LIKE '54.%' THEN 'httpbin.org API'
        WHEN dstaddr LIKE '52.%' OR dstaddr LIKE '16.%' THEN 'AWS-Service'
        WHEN dstport = 443 THEN 'HTTPS-External'
        WHEN dstport = 80 THEN 'HTTP-External'
        ELSE 'Other-External'
    END as service_type,
    ROUND(SUM(bytes)/1024.0/1024.0/1024.0, 2) as gb_transferred,
    ROUND(SUM(bytes)/1024.0/1024.0/1024.0 * 0.045, 2) as nat_processing_cost_usd,
    COUNT(*) as connection_count
FROM vpc_flow_logs_db.vpc_flow_logs 
WHERE srcaddr LIKE '10.0.%' 
  AND dstaddr NOT LIKE '10.0.%'
  AND year >= '2025' AND month >= '09' AND day >= '26'
GROUP BY srcaddr, dstaddr, dstport, 4
ORDER BY gb_transferred DESC
LIMIT 10;
```

### 3.4 Service Communication Analysis
```sql
-- Analyze traffic by service type and port
SELECT 
    dstport,
    CASE 
        WHEN dstport = 80 THEN 'HTTP-Web-Server'
        WHEN dstport = 443 THEN 'HTTPS-Secure-Web'
        WHEN dstport = 22 THEN 'SSH-Remote-Access'
        WHEN dstport = 8080 THEN 'Application-Server'
        WHEN dstport = 3306 THEN 'MySQL-Database'
        WHEN dstport = 5432 THEN 'PostgreSQL-Database'
        WHEN dstport = 6379 THEN 'Redis-Cache'
        WHEN dstport = 9200 THEN 'Elasticsearch'
        WHEN dstport BETWEEN 1024 AND 65535 THEN 'Ephemeral-Port'
        ELSE 'System-Service'
    END as service_type,
    ROUND(SUM(bytes)/1024.0/1024.0/1024.0, 2) as gb_transferred,
    ROUND(AVG(bytes), 0) as avg_bytes_per_connection,
    COUNT(*) as connection_count,
    COUNT(DISTINCT srcaddr) as unique_sources,
    COUNT(DISTINCT dstaddr) as unique_destinations
FROM vpc_flow_logs_db.vpc_flow_logs 
WHERE year >= '2025' AND month >= '09' AND day >= '26'
  AND (
    dstport IN (22, 80, 443, 3306, 5432, 6379, 8080, 9200) OR
    (dstport BETWEEN 1024 AND 65535 AND bytes > 1000000)
  )
GROUP BY dstport, 2
ORDER BY gb_transferred DESC
LIMIT 15;
```

**Analysis tips:**
- High connection count + low bytes = health checks/monitoring
- Low connection count + high bytes = bulk data transfers
- Ephemeral ports often indicate application-level communication

---

## Step 4: Interpreting Results and Taking Action

### 4.1 Expected Results from Demo Environment

After running the queries, you should see:

**Daily Traffic Patterns:**
- **Inter-AZ Traffic**: ~28.8 GB/day ($0.58/day = $17.40/month)
- **NAT Gateway Traffic**: ~28.8 GB/day ($1.30/day = $39.00/month)
- **Total Cost Impact**: $1.88/day = $56.40/month = $676.80/year

### 4.2 Cost Optimization Opportunities

**Immediate Actions:**
1. **Reconfigure Load Balancer**: Prefer same-AZ routing
2. **Optimize Data Sync**: Reduce frequency or batch transfers
3. **Implement Caching**: Reduce redundant data transfers

**Architecture Changes:**
1. **Co-locate Services**: Move related services to same AZ
2. **Use S3 for Cross-AZ Data**: Instead of direct instance communication
3. **VPC Endpoints**: Eliminate NAT Gateway costs for AWS services
4. **Connection Pooling**: Reduce connection overhead

**Expected Savings:**
- 70-80% reduction in unnecessary traffic
- $400-500 annual savings for this demo environment
- 1,000%+ ROI on investigation time

### 4.3 Ongoing Monitoring Process

**Monthly Workflow:**
1. **Cost Review**: Identify anomalies in AWS Cost Explorer
2. **Flow Logs Analysis**: Run Athena queries to understand patterns
3. **Cost Attribution**: Map network costs to specific applications
4. **Optimization**: Implement data-driven architecture changes
5. **Monitoring**: Set up alerts for future anomalies

**Executive Summary Query:**
```sql
-- Monthly cost summary for reporting
SELECT 
    'Current Month' as period,
    ROUND(SUM(bytes)/1024.0/1024.0/1024.0, 2) as total_gb,
    ROUND(SUM(CASE 
        WHEN srcaddr LIKE '10.0.%' AND dstaddr LIKE '10.0.%' 
        THEN bytes ELSE 0 END)/1024.0/1024.0/1024.0 * 0.02, 2) as inter_az_cost,
    ROUND(SUM(CASE 
        WHEN srcaddr LIKE '10.0.%' AND dstaddr NOT LIKE '10.0.%' 
        THEN bytes ELSE 0 END)/1024.0/1024.0/1024.0 * 0.045, 2) as nat_cost,
    ROUND(SUM(CASE 
        WHEN srcaddr LIKE '10.0.%' AND dstaddr NOT LIKE '10.0.%' 
        THEN bytes ELSE 0 END)/1024.0/1024.0/1024.0 * 0.09, 2) as internet_egress_cost
FROM vpc_flow_logs_db.vpc_flow_logs
WHERE year = '2025' AND month = '09';
```

---

## Step 5: Advanced Analysis (Optional)

### 5.1 Integration with Cost and Usage Reports

For complete cost attribution, you can join VPC Flow Logs with CUR data:

```sql
-- See cur-flowlogs-join-query.sql for complete example
-- This correlates actual network usage with billed costs
```

### 5.2 Automation with Lambda

Create automated cost analysis:

```python
# Lambda function to run daily analysis
import boto3
import json

def lambda_handler(event, context):
    athena = boto3.client('athena')
    
    query = """
    SELECT 
        ROUND(SUM(bytes)/1024.0/1024.0/1024.0 * 0.045, 2) as daily_nat_cost
    FROM vpc_flow_logs_db.vpc_flow_logs
    WHERE year = '2025' AND month = '09' AND day = '26'
      AND srcaddr LIKE '10.0.%' AND dstaddr NOT LIKE '10.0.%'
    """
    
    # Execute query and send alert if cost > threshold
    # Implementation details...
```

---

## Step 6: Cleanup

### 6.1 Stop Traffic Generation
```bash
# Traffic generators stop automatically when instances terminate
echo "Traffic generators will stop when stack is deleted"
```

### 6.2 Delete Resources
```bash
# Delete CloudFormation stack
aws cloudformation delete-stack \
  --stack-name vpc-flow-logs-lab \
  --region us-east-1

# Optionally delete S3 bucket (if no longer needed)
# aws s3 rb s3://$BUCKET_NAME --force
```

---

## Production Implementation Considerations

### Cost Management
- **Flow Logs Cost**: ~$0.50 per million records
- **S3 Storage**: Use lifecycle policies for long-term retention
- **Athena Queries**: Optimize with partitioning and compression

### Security
- Restrict S3 bucket access with proper IAM policies
- Use VPC endpoints for Athena to avoid internet egress
- Enable S3 bucket encryption

### Scalability
- Use multiple S3 buckets for very large environments
- Consider AWS Glue for ETL processing of flow logs
- Implement automated alerting with CloudWatch and SNS

### Best Practices
- Enable flow logs on all VPCs and subnets
- Use consistent tagging for cost attribution
- Regular review and optimization of network architecture
- Document findings and share with development teams

---

## Troubleshooting

### Common Issues

**No data in Athena queries:**
- Check S3 bucket permissions
- Verify flow logs are enabled and publishing
- Ensure correct date range in queries

**High Athena costs:**
- Use date partitioning in WHERE clauses
- Limit result sets with LIMIT clause
- Consider creating materialized views for frequent queries

**Slow query performance:**
- Use partition projection in table definition
- Optimize queries to scan minimal data
- Consider converting to Parquet format

### Support Resources
- AWS VPC Flow Logs Documentation
- AWS Athena Best Practices Guide
- AWS Cost Optimization Hub

---

## Summary

This implementation guide provides a complete solution for:

✅ **Identifying network cost drivers** with precise traffic analysis  
✅ **Quantifying cost impact** with actual usage data  
✅ **Implementing optimizations** based on data-driven insights  
✅ **Establishing ongoing monitoring** for continuous cost management  

**Expected ROI**: 1,000%+ return on implementation effort through network cost optimization.

**Time to Value**: Results available within 24 hours of deployment.