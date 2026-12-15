-- 0046_restore_20w50_18l_4_buckets.sql
-- ---------------------------------------------------------------------
-- Chủ xác nhận 15/12/2026: Torbomaster 100 20W50 18L tại Apeiron
-- thực tế còn 40 xô (khớp file kế toán), không phải 36. Phiếu điều
-- chỉnh giảm 4 xô ngày 24/11/2026 17:27 lúc lên hệ thống là sai.
-- Hoàn lại bằng điều chỉnh tăng 4 xô vào lô OWN-2611-0005 tại kho
-- Apeiron. Chỉ chạy khi lô đang đúng 36 xô — chạy lại là no-op.
-- ---------------------------------------------------------------------
BEGIN;

INSERT INTO public.stock_movements
  (batch_id, movement_kind, qty, from_location_id, to_location_id,
   ref_doc_type, note)
SELECT b.id, 'ADJUSTMENT', 4, null, bl.location_id,
       'STOCK_ADJUSTMENT',
       'Hoàn lại điều chỉnh giảm 4 xô ngày 24/11/2026 — chủ xác nhận 15/12/2026 thực tế tại Apeiron còn 40 xô, khớp file kế toán.'
  FROM public.stock_batches b
  JOIN public.batch_locations bl ON bl.batch_id = b.id
 WHERE b.batch_code = 'OWN-2611-0005'
   AND b.qty_on_hand = 36
   AND bl.qty = 36;

DO $$
DECLARE
  v_qty integer;
BEGIN
  SELECT qty_on_hand INTO v_qty FROM public.stock_batches
   WHERE batch_code = 'OWN-2611-0005';
  IF v_qty <> 40 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: lo OWN-2611-0005 dang % xo, ky vong 40.', v_qty;
  END IF;
  RAISE NOTICE 'POST-CHECK | 0046 OK | OWN-2611-0005 = 40 xo';
END $$;

COMMIT;
