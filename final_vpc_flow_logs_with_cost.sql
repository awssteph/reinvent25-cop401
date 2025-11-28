WITH vpc AS (

SELECT 
   CASE 
        WHEN srcaddr LIKE '###.###.###.%' THEN 'AZ1-Public'
        WHEN srcaddr LIKE '###.###.###.%' THEN 'AZ1-Private'
        WHEN srcaddr LIKE '###.###.###.%' THEN 'AZ2-Public'
        WHEN srcaddr LIKE '###.###.###.%' THEN 'AZ2-Private'
        WHEN srcaddr IN ('###.###.###', '###.###.###.###') THEN 'NAT-Gateway-AZ1'
        WHEN srcaddr IN ('###.###.###.###', '###.###.###.###') THEN 'NAT-Gateway-AZ2'
        ELSE 'Internet or AWS Services' 
    END as source_location,
    
    CASE 
        WHEN dstaddr LIKE '###.###.###.%' THEN 'AZ1-Public'
        WHEN dstaddr LIKE '###.###.###.%' THEN 'AZ1-Private'
        WHEN dstaddr LIKE '###.###.###.%' THEN 'AZ2-Public'
        WHEN dstaddr LIKE '###.###.###.%' THEN 'AZ2-Private'
        WHEN dstaddr IN ('###.###.###', '###.###.###.###') THEN 'NAT-Gateway-AZ1'
        WHEN dstaddr IN ('###.###.###.###', '###.###.###.###') THEN 'NAT-Gateway-AZ2'
        ELSE 'Internet or AWS Services' 
    END as destination_location,
sum(bytes/1024.0/1024.0/1024.0) as sum_g_bytes

FROM "vpc_flow_logs_analysis"."vpc_flow_logs" 
WHERE month IN ('09','10')
GROUP BY 1,2
ORDER BY 3 DESC

limit 10

)


SELECT *,
CASE WHEN source_location LIKE '%NAT%' OR destination_location LIKE '%NAT%' THEN sum_g_bytes * 0.045 ELSE 0 END as nat_usd,
CASE WHEN source_location LIKE '%AZ1%' AND destination_location LIKE '%AZ2%' THEN sum_g_bytes * 0.02
     WHEN source_location LIKE '%AZ2%' AND destination_location LIKE '%AZ1%' THEN sum_g_bytes * 0.02
     ELSE 0
END as dt_usd


FROM vpc