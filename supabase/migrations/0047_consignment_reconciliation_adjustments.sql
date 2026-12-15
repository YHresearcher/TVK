-- 0047_consignment_reconciliation_adjustments.sql
-- ---------------------------------------------------------------------
-- Đối soát ký gửi: công thức cũ "gửi = bán + trả + còn giữ" không tính
-- phiếu điều chỉnh (ADJUSTMENT) tại kho đối tác nên báo lệch giả
-- (Apeiron lệch −2 sau 0045/0046). Thêm cột qty_adjusted (ròng điều
-- chỉnh tại kho đối tác: tăng +, giảm −) vào cuối cả hai view; công
-- thức đúng: gửi + điều chỉnh = bán + trả + còn giữ.
-- Cột mới APPEND CUỐI (CREATE OR REPLACE VIEW khớp cột theo vị trí).
-- ---------------------------------------------------------------------
BEGIN;

CREATE OR REPLACE VIEW public.v_partner_consignment
WITH (security_invoker = true) AS
SELECT pt.id AS partner_id, pt.name AS partner_name,
       COALESCE((SELECT SUM(m.qty) FROM public.stock_movements m
                  JOIN public.locations l ON l.id = m.to_location_id
                  WHERE l.partner_id = pt.id AND m.movement_kind = 'OUT_CONSIGNMENT'), 0) AS qty_sent,
       COALESCE((SELECT SUM(m.qty) FROM public.stock_movements m
                  JOIN public.locations l ON l.id = m.from_location_id
                  WHERE l.partner_id = pt.id AND m.movement_kind = 'OUT_SALE'), 0) AS qty_consumed,
       COALESCE((SELECT SUM(m.qty) FROM public.stock_movements m
                  JOIN public.locations lf ON lf.id = m.from_location_id
                  JOIN public.locations lt ON lt.id = m.to_location_id
                  WHERE lf.partner_id = pt.id AND lt.location_kind = 'OWN_WAREHOUSE'
                    AND m.movement_kind IN ('TRANSFER','IN_RETURN')), 0) AS qty_returned,
       COALESCE((SELECT SUM(bl.qty) FROM public.batch_locations bl
                  JOIN public.locations l ON l.id = bl.location_id
                  WHERE l.partner_id = pt.id), 0) AS qty_still_at_partner,
       COALESCE((SELECT SUM(amount - amount_paid) FROM public.partner_receivables pr
                  WHERE pr.partner_id = pt.id AND pr.status IN ('UNPAID','PARTIAL')), 0) AS receivable_outstanding,
       COALESCE((SELECT SUM(CASE WHEN lt.partner_id = pt.id THEN m.qty ELSE -m.qty END)
                   FROM public.stock_movements m
                   LEFT JOIN public.locations lf ON lf.id = m.from_location_id
                   LEFT JOIN public.locations lt ON lt.id = m.to_location_id
                  WHERE m.movement_kind = 'ADJUSTMENT'
                    AND (lf.partner_id = pt.id OR lt.partner_id = pt.id)), 0) AS qty_adjusted
FROM public.partners pt;

CREATE OR REPLACE VIEW public.v_partner_consignment_by_line
WITH (security_invoker = true) AS
WITH lines AS (
  SELECT DISTINCT business_line_id FROM public.products
),
sent AS (
  SELECT l.partner_id, p.business_line_id, SUM(m.qty)::bigint AS qty
  FROM public.stock_movements m
  JOIN public.locations l ON l.id = m.to_location_id
  JOIN public.stock_batches b ON b.id = m.batch_id
  JOIN public.products p ON p.id = b.product_id
  WHERE m.movement_kind = 'OUT_CONSIGNMENT'
  GROUP BY l.partner_id, p.business_line_id
),
consumed AS (
  SELECT l.partner_id, p.business_line_id, SUM(m.qty)::bigint AS qty
  FROM public.stock_movements m
  JOIN public.locations l ON l.id = m.from_location_id
  JOIN public.stock_batches b ON b.id = m.batch_id
  JOIN public.products p ON p.id = b.product_id
  WHERE m.movement_kind = 'OUT_SALE'
  GROUP BY l.partner_id, p.business_line_id
),
returned AS (
  SELECT lf.partner_id, p.business_line_id, SUM(m.qty)::bigint AS qty
  FROM public.stock_movements m
  JOIN public.locations lf ON lf.id = m.from_location_id
  JOIN public.locations lt ON lt.id = m.to_location_id AND lt.location_kind = 'OWN_WAREHOUSE'
  JOIN public.stock_batches b ON b.id = m.batch_id
  JOIN public.products p ON p.id = b.product_id
  WHERE m.movement_kind IN ('TRANSFER', 'IN_RETURN')
  GROUP BY lf.partner_id, p.business_line_id
),
still AS (
  SELECT l.partner_id, p.business_line_id, SUM(bl.qty)::bigint AS qty
  FROM public.batch_locations bl
  JOIN public.locations l ON l.id = bl.location_id
  JOIN public.stock_batches b ON b.id = bl.batch_id
  JOIN public.products p ON p.id = b.product_id
  WHERE l.partner_id IS NOT NULL
  GROUP BY l.partner_id, p.business_line_id
),
adjusted AS (
  SELECT COALESCE(lt.partner_id, lf.partner_id) AS partner_id,
         p.business_line_id,
         SUM(CASE WHEN lt.partner_id IS NOT NULL THEN m.qty ELSE -m.qty END)::bigint AS qty
  FROM public.stock_movements m
  LEFT JOIN public.locations lf ON lf.id = m.from_location_id
  LEFT JOIN public.locations lt ON lt.id = m.to_location_id
  JOIN public.stock_batches b ON b.id = m.batch_id
  JOIN public.products p ON p.id = b.product_id
  WHERE m.movement_kind = 'ADJUSTMENT'
    AND (lf.partner_id IS NOT NULL OR lt.partner_id IS NOT NULL)
  GROUP BY COALESCE(lt.partner_id, lf.partner_id), p.business_line_id
),
recv AS (
  SELECT partner_id, business_line_id,
         SUM(amount - amount_paid)::numeric(15,2) AS outstanding
  FROM public.partner_receivables
  WHERE status IN ('UNPAID', 'PARTIAL')
  GROUP BY partner_id, business_line_id
)
SELECT pt.id AS partner_id,
       bln.business_line_id,
       COALESCE(s.qty, 0)::bigint AS qty_sent,
       COALESCE(c.qty, 0)::bigint AS qty_consumed,
       COALESCE(r.qty, 0)::bigint AS qty_returned,
       COALESCE(st.qty, 0)::bigint AS qty_still_at_partner,
       COALESCE(rv.outstanding, 0)::numeric(15,2) AS receivable_outstanding,
       COALESCE(adj.qty, 0)::bigint AS qty_adjusted
FROM public.partners pt
CROSS JOIN lines bln
LEFT JOIN sent s ON s.partner_id = pt.id AND s.business_line_id IS NOT DISTINCT FROM bln.business_line_id
LEFT JOIN consumed c ON c.partner_id = pt.id AND c.business_line_id IS NOT DISTINCT FROM bln.business_line_id
LEFT JOIN returned r ON r.partner_id = pt.id AND r.business_line_id IS NOT DISTINCT FROM bln.business_line_id
LEFT JOIN still st ON st.partner_id = pt.id AND st.business_line_id IS NOT DISTINCT FROM bln.business_line_id
LEFT JOIN adjusted adj ON adj.partner_id = pt.id AND adj.business_line_id IS NOT DISTINCT FROM bln.business_line_id
LEFT JOIN recv rv ON rv.partner_id = pt.id AND rv.business_line_id IS NOT DISTINCT FROM bln.business_line_id
WHERE COALESCE(s.qty, 0) <> 0
   OR COALESCE(c.qty, 0) <> 0
   OR COALESCE(r.qty, 0) <> 0
   OR COALESCE(st.qty, 0) <> 0
   OR COALESCE(adj.qty, 0) <> 0
   OR COALESCE(rv.outstanding, 0) <> 0;

GRANT SELECT ON public.v_partner_consignment TO authenticated;
GRANT SELECT ON public.v_partner_consignment_by_line TO authenticated;

DO $$
DECLARE
  v_bad integer;
BEGIN
  SELECT COUNT(*) INTO v_bad
    FROM public.v_partner_consignment
   WHERE qty_sent + qty_adjusted <> qty_consumed + qty_returned + qty_still_at_partner;
  RAISE NOTICE 'POST-CHECK | 0047 | doi tac con lech sau khi tinh dieu chinh: %', v_bad;
END $$;

COMMIT;
