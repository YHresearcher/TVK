-- 0045_remove_duplicate_gift.sql
-- ---------------------------------------------------------------------
-- Hàng tặng Apeiron (1 xô Turbomaster 600 15W-40 18L + 1 xô
-- Lubemaster Hydraulic 68 20L, HĐ 760 ngày 11/11/2026) đã nằm sẵn
-- trong phiếu nhập PN-2611-0003 (HĐ 709) dưới lô OWN-2611-0008/0009.
-- Ngày 14/12/2026 nhập thêm PN-2612-0005 + GK-2612-0002 tạo lô
-- OWN-2612-0006/0007 — nhập trùng. Chủ xác nhận 14/12/2026: hàng
-- tặng chỉ ghi nhận 1 lần.
-- Sổ kho bất biến nên không xoá dòng: ghi điều chỉnh giảm 1 xô mỗi
-- lô tại kho Apeiron, kèm ghi chú trên 2 phiếu trùng. Giá trị tồn
-- không đổi (giá vốn 0). Chạy lại là no-op (chỉ khi lô còn đúng 1).
-- ---------------------------------------------------------------------
BEGIN;

INSERT INTO public.stock_movements
  (batch_id, movement_kind, qty, from_location_id, to_location_id,
   ref_doc_type, note)
SELECT b.id, 'ADJUSTMENT', 1, bl.location_id, null,
       'STOCK_ADJUSTMENT',
       'Xoá nhập trùng hàng tặng HĐ 760 ngày 11/11/2026 — đã ghi trong PN-2611-0003 (HĐ 709); chủ xác nhận 14/12/2026 chỉ ghi nhận 1 lần.'
  FROM public.stock_batches b
  JOIN public.batch_locations bl ON bl.batch_id = b.id
 WHERE b.batch_code IN ('OWN-2612-0006', 'OWN-2612-0007')
   AND b.unit_cost = 0
   AND b.qty_on_hand = 1
   AND bl.qty = 1;

UPDATE public.purchase_receipts
   SET note = coalesce(note || ' | ', '') ||
       'Đã điều chỉnh giảm toàn bộ 14/12/2026 do nhập trùng hàng tặng HĐ 760 (đã có trong PN-2611-0003).'
 WHERE doc_code = 'PN-2612-0005'
   AND coalesce(note, '') NOT LIKE '%nhập trùng hàng tặng HĐ 760%';

UPDATE public.consignment_out_slips
   SET note = coalesce(note || ' | ', '') ||
       'Đã điều chỉnh giảm toàn bộ 14/12/2026 do nhập trùng hàng tặng HĐ 760 (đã có trong PN-2611-0003).'
 WHERE doc_code = 'GK-2612-0002'
   AND coalesce(note, '') NOT LIKE '%nhập trùng hàng tặng HĐ 760%';

DO $$
DECLARE
  v_bad integer;
BEGIN
  SELECT count(*) INTO v_bad FROM public.stock_batches
   WHERE batch_code IN ('OWN-2612-0006', 'OWN-2612-0007')
     AND qty_on_hand <> 0;
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: % lo tang trung chua ve 0.', v_bad;
  END IF;
  RAISE NOTICE 'POST-CHECK | 0045 OK | 2 lo tang trung da dieu chinh ve 0';
END $$;

COMMIT;
