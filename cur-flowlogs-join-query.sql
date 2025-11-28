-- CUR 2.0 + VPC Flow Logs Join Query
-- Correlates actual network usage with billed costs for precise attribution

WITH flow_summary AS (
  SELECT 
    DATE(year || '-' || LPAD(month, 2, '0') || '-' || LPAD(day, 2, '0')) as usage_date,
    srcaddr,
    dstaddr,
    CASE 
      WHEN srcaddr LIKE '10.0.%' AND dstaddr NOT LIKE '10.0.%' THEN 'NAT-Gateway'
      WHEN srcaddr LIKE '10.0.%' AND dstaddr LIKE '10.0.%' THEN 'Inter-AZ'
      ELSE 'Inbound'
    END as traffic_type,
    ROUND(SUM(bytes)/1024.0/1024.0/1024.0, 3) as gb_transferred
  FROM vpc_flow_logs_analysis.vpc_flow_logs
  WHERE year >= '2025' AND month >= '09' AND day >= '26'
  GROUP BY 1, 2, 3, 4
),
cur_summary AS (
  SELECT 
    line_item_usage_start_date as usage_date,
    line_item_resource_id,
    line_item_usage_type,
    SUM(line_item_unblended_cost) as actual_cost,
    SUM(line_item_usage_amount) as usage_amount
  FROM cid_data_export.cur2
  WHERE line_item_usage_start_date >= DATE('2025-10-01')
    AND (
      line_item_usage_type LIKE '%DataTransfer%' OR
      line_item_usage_type LIKE '%NatGateway%' OR
      line_item_product_code = 'AmazonVPC'
    )
  GROUP BY 1, 2, 3
)
SELECT 
  f.usage_date,
  f.traffic_type,
  f.gb_transferred,
  c.line_item_usage_type,
  c.actual_cost,
  c.usage_amount,
  ROUND(f.gb_transferred * 
    CASE 
      WHEN f.traffic_type = 'NAT-Gateway' THEN 0.045
      WHEN f.traffic_type = 'Inter-AZ' THEN 0.02
      ELSE 0.09
    END, 2) as calculated_cost,
  ROUND(c.actual_cost - (f.gb_transferred * 
    CASE 
      WHEN f.traffic_type = 'NAT-Gateway' THEN 0.045
      WHEN f.traffic_type = 'Inter-AZ' THEN 0.02
      ELSE 0.09
    END), 2) as cost_variance
FROM flow_summary f
FULL OUTER JOIN cur_summary c 
  ON f.usage_date = c.usage_date
  AND (
    (f.traffic_type = 'NAT-Gateway' AND c.line_item_usage_type LIKE '%NatGateway%') OR
    (f.traffic_type = 'Inter-AZ' AND c.line_item_usage_type LIKE '%DataTransfer-Regional%') OR
    (f.traffic_type = 'Inbound' AND c.line_item_usage_type LIKE '%DataTransfer-In%')
  )
ORDER BY f.usage_date DESC, c.actual_cost DESC;