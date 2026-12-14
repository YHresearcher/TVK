-- 0044_cost_incl_vat.sql
-- ---------------------------------------------------------------------
-- QUYẾT ĐỊNH CỦA CHỦ 14/12/2026: hàng hoá đều tính VAT — giá vốn
-- (unit_cost của lô) phải GỒM VAT cho mọi mặt hàng, khớp file kế
-- toán. Trước đây: hàng Howo nhập Trung Quốc + nhớt Apeiron giá vốn
-- đã gồm VAT; riêng 2 phiếu mua trong nước PN-2612-0001 (Kim Phúc
-- HĐ 1511) và PN-2612-0002 (Ô Tô Hàn Quốc HĐ 7770) giá vốn chưa VAT
-- (thiết kế 0036 giữ giá vốn chưa VAT, VAT chỉ cộng vào phải trả).
-- Lệch tồn kho phụ tùng so với file kế toán: 1.880.172đ.
--
-- SỬA:
-- 1. Backfill unit_cost của 2 lô: 650.000 -> 702.000 (x8);
--    1.830.215 -> 1.976.632,20 (x10). Chỉ khi giá hiện tại đúng số
--    cũ — chạy lại là no-op. Không đổi số lượng, phải trả, quỹ.
--    purchase_receipt_items giữ nguyên giá chưa VAT (cơ sở của
--    total_before_tax / total_vat trên phiếu nhập).
-- 2. confirm_purchase_receipt: lô tạo ra có unit_cost =
--    round(giá nhập chưa VAT * (1 + vat_rate/100), 2) — giá vốn
--    gồm VAT. Phiếu nhập giá gồm VAT sẵn thì để vat_rate = 0 như
--    hiện nay (nhớt, hàng Trung Quốc) — không đổi hành vi.
--    Tổng phiếu / phải trả giữ nguyên công thức 0036.
-- KHÔNG ĐỔI: chứng từ bán đã ghi (giá vốn bán lưu snapshot riêng),
-- lô vỏ xe PN-2612-0004 đã bán hết, tồn kho nhớt/Howo.
-- ---------------------------------------------------------------------
BEGIN;

-- 1. Backfill 2 lô mua trong nước.
UPDATE public.stock_batches b
   SET unit_cost = 702000
  FROM public.purchase_receipts pr
 WHERE b.source_doc_type = 'PURCHASE_RECEIPT'
   AND b.source_doc_id = pr.id
   AND pr.doc_code = 'PN-2612-0001'
   AND b.unit_cost = 650000;

UPDATE public.stock_batches b
   SET unit_cost = 1976632.20
  FROM public.purchase_receipts pr
 WHERE b.source_doc_type = 'PURCHASE_RECEIPT'
   AND b.source_doc_id = pr.id
   AND pr.doc_code = 'PN-2612-0002'
   AND b.unit_cost = 1830215;

-- 2. confirm_purchase_receipt: thân hàm giữ nguyên 0036, chỉ đổi
-- unit_cost khi tạo lô thành giá gồm VAT.
CREATE OR REPLACE FUNCTION public.confirm_purchase_receipt(p_receipt_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r record;
  item record;
  v_batch uuid;
  v_total numeric;
  v_before_tax numeric;
  v_vat numeric;
  v_rate numeric;
  v_pay_days integer;
BEGIN
  IF current_app_role() IS NULL OR current_app_role() NOT IN ('OWNER','WAREHOUSE') THEN
    RAISE EXCEPTION 'Chỉ Chủ cửa hàng và Thủ kho mới được xác nhận phiếu nhập.';
  END IF;
  SELECT * INTO r FROM purchase_receipts WHERE id = p_receipt_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy phiếu nhập %', p_receipt_id; END IF;
  IF r.status <> 'DRAFT' THEN RAISE EXCEPTION 'Phiếu % không ở trạng thái nháp', r.doc_code; END IF;

  v_rate := coalesce(r.vat_rate, 0);
  IF v_rate < 0 OR v_rate > 100 THEN
    RAISE EXCEPTION 'Thuế suất GTGT của phiếu % không hợp lệ: % phần trăm.', r.doc_code, v_rate;
  END IF;

  FOR item IN SELECT * FROM purchase_receipt_items WHERE receipt_id = p_receipt_id LOOP
    -- Giá vốn của lô GỒM VAT (quyết định 14/12/2026, migration 0044).
    INSERT INTO stock_batches (product_id, ownership, supplier_id, unit_cost, qty_received,
                               received_date, source_doc_type, source_doc_id, expiry_date, created_by)
    VALUES (item.product_id, 'OWNED', null,
            round(item.unit_cost * (1 + v_rate / 100), 2), item.qty,
            r.receipt_date, 'PURCHASE_RECEIPT', r.id, item.expiry_date, r.created_by)
    RETURNING id INTO v_batch;

    UPDATE purchase_receipt_items SET batch_id = v_batch WHERE id = item.id;

    INSERT INTO stock_movements (batch_id, movement_kind, qty, from_location_id, to_location_id,
                                 ref_doc_type, ref_doc_id, created_by)
    VALUES (v_batch, 'IN_PURCHASE', item.qty, null, r.warehouse_id,
            'PURCHASE_RECEIPT', r.id, r.created_by);
  END LOOP;

  -- Trước-thuế = tổng giá nhập chưa VAT; VAT tính trên trước-thuế.
  SELECT coalesce(sum(qty * unit_cost), 0) INTO v_before_tax
    FROM purchase_receipt_items WHERE receipt_id = p_receipt_id;
  v_vat := round(v_before_tax * v_rate / 100, 2);
  v_total := v_before_tax + v_vat;

  UPDATE purchase_receipts
     SET status = 'CONFIRMED',
         total_amount = v_total,
         total_before_tax = v_before_tax,
         total_vat = v_vat
   WHERE id = p_receipt_id;

  IF v_total > 0
     AND NOT EXISTS (SELECT 1 FROM supplier_payables WHERE purchase_receipt_id = p_receipt_id) THEN
    SELECT purchase_pay_days INTO v_pay_days FROM suppliers WHERE id = r.supplier_id;
    INSERT INTO supplier_payables (supplier_id, source_kind, purchase_receipt_id,
                                   amount, amount_before_tax, amount_vat, due_date)
    VALUES (r.supplier_id, 'PURCHASE', p_receipt_id,
            v_total, v_before_tax, v_vat,
            r.receipt_date + coalesce(v_pay_days, 30));
  END IF;
END $$;

-- Kiểm chứng cuối migration.
DO $$
DECLARE
  v_bad integer;
BEGIN
  SELECT count(*) INTO v_bad
    FROM public.stock_batches b
    JOIN public.purchase_receipts pr ON pr.id = b.source_doc_id
   WHERE b.source_doc_type = 'PURCHASE_RECEIPT'
     AND ((pr.doc_code = 'PN-2612-0001' AND b.unit_cost <> 702000)
       OR (pr.doc_code = 'PN-2612-0002' AND b.unit_cost <> 1976632.20));
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: % lo PN-2612-0001/0002 chua dung gia von gom VAT.', v_bad;
  END IF;
  RAISE NOTICE 'POST-CHECK | 0044 OK | gia von 2 lo mua trong nuoc da gom VAT, confirm_purchase_receipt tao lo gom VAT';
END $$;

COMMIT;
