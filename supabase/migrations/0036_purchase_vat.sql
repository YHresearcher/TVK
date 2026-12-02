-- 0036_purchase_vat.sql
-- ---------------------------------------------------------------------
-- VẤN ĐỀ (phát hiện 02/12/2026 khi đối chiếu HĐ mua 1511 / 7770):
-- Hoá đơn mua — bán đều phải có VAT, nhưng bên mua chưa có VAT ở đâu
-- cả: form phiếu nhập (PN) không có ô VAT, createPurchaseReceiptAction
-- không đọc VAT, confirm_purchase_receipt (0021) ghi khoản phải trả
-- bằng sum(qty * unit_cost) — tức giá CHƯA VAT. Kết quả: PN-2612-0001
-- (Kim Phúc, HĐ 1511) ghi phải trả 5.200.000đ thay vì 5.616.000đ,
-- PN-2612-0002 (Ô Tô Hàn Quốc, HĐ 7770) ghi 18.302.150đ thay vì
-- 19.766.322đ — thiếu đúng phần VAT đầu vào 416.000đ + 1.464.172đ
-- = 1.880.172đ. Bên bán đã có tầng VAT đầy đủ (vat_invoices +
-- create_vat_invoice, 0029); bên mua không có gì tương tự.
--
-- SỬA (đối xứng bên bán, nhưng KHÔNG lập bảng hoá đơn đầu vào mới —
-- 1 hoá đơn NCC gắn 1:1 với 1 phiếu nhập qua supplier_invoice_no):
-- 1. purchase_receipts: thêm vat_rate (mặc định 8), total_before_tax,
--    total_vat, supplier_invoice_symbol, supplier_invoice_date.
-- 2. supplier_payables: thêm amount_before_tax, amount_vat (chỉ dùng
--    cho khoản source_kind = 'PURCHASE').
-- 3. confirm_purchase_receipt viết lại (dựa đúng thân hàm 0021, chỉ
--    đổi khối tổng tiền / khoản phải trả): trước-thuế = sum(qty *
--    unit_cost) — GIÁ VỐN GIỮ NGUYÊN CHƯA VAT, không đội giá vốn lên;
--    VAT = ROUND(trước-thuế * vat_rate / 100, 2); tổng = trước-thuế
--    + VAT; khoản phải trả ghi amount = tổng (đủ VAT) kèm tách cột.
--    Công thức nhân (không phải chia 1,08 như 0029) vì ở đây cơ sở
--    là giá chưa VAT — hoá đơn giấy cũng tính VAT = trước-thuế * 8%
--    (5.200.000 * 8% = 416.000; 18.302.150 * 8% = 1.464.172, đều
--    tròn đồng, khớp đúng tổng hoá đơn). vat_rate NULL (phiếu nháp
--    tạo trước 0036) được coi như 0 — hành vi cũ giữ nguyên.
-- 4. Backfill 2 phiếu live trong cùng migration (chỉ khi chưa trả
--    đồng nào và số tiền vẫn đúng số cũ — chạy lại là no-op).
-- KHÔNG ĐỔI: unit_cost, lô hàng, tồn kho, chứng từ bán, hoá đơn
-- GTGT 54/55. KHÔNG thêm trang sổ VAT đầu vào / VAT phải nộp ròng
-- (việc riêng, làm sau). KHÔNG đổi quy tắc VAT của import Excel
-- (đang gộp VAT vào giá vốn — cần quyết riêng).
-- ---------------------------------------------------------------------
BEGIN;

ALTER TABLE public.purchase_receipts
  ADD COLUMN IF NOT EXISTS vat_rate numeric(5,2) DEFAULT 8,
  ADD COLUMN IF NOT EXISTS total_before_tax numeric(15,2),
  ADD COLUMN IF NOT EXISTS total_vat numeric(15,2),
  ADD COLUMN IF NOT EXISTS supplier_invoice_symbol text,
  ADD COLUMN IF NOT EXISTS supplier_invoice_date date;

ALTER TABLE public.supplier_payables
  ADD COLUMN IF NOT EXISTS amount_before_tax numeric(15,2),
  ADD COLUMN IF NOT EXISTS amount_vat numeric(15,2);

COMMENT ON COLUMN public.purchase_receipts.vat_rate IS 'Thuế suất GTGT đầu vào (%) của hoá đơn NCC, mặc định 8 (migration 0036)';
COMMENT ON COLUMN public.purchase_receipts.total_before_tax IS 'Tổng tiền nhập chưa VAT = sum(qty * unit_cost), giá vốn giữ nguyên chưa VAT (migration 0036)';
COMMENT ON COLUMN public.purchase_receipts.total_vat IS 'VAT đầu vào = ROUND(trước-thuế * vat_rate / 100, 2) (migration 0036)';
COMMENT ON COLUMN public.purchase_receipts.supplier_invoice_symbol IS 'Ký hiệu hoá đơn GTGT của NCC, vd 1C26TKP (migration 0036)';
COMMENT ON COLUMN public.purchase_receipts.supplier_invoice_date IS 'Ngày hoá đơn GTGT của NCC (migration 0036)';
COMMENT ON COLUMN public.supplier_payables.amount_before_tax IS 'Phải trả chưa VAT, chỉ dùng cho khoản mua hàng (migration 0036)';
COMMENT ON COLUMN public.supplier_payables.amount_vat IS 'VAT đầu vào trong khoản phải trả, chỉ dùng cho khoản mua hàng (migration 0036)';

-- confirm_purchase_receipt: thân hàm giữ nguyên 0021, chỉ đổi khối
-- tổng tiền / khoản phải trả mua hàng (xem đầu file).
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

  FOR item IN SELECT * FROM purchase_receipt_items WHERE receipt_id = p_receipt_id LOOP
    INSERT INTO stock_batches (product_id, ownership, supplier_id, unit_cost, qty_received,
                               received_date, source_doc_type, source_doc_id, expiry_date, created_by)
    VALUES (item.product_id, 'OWNED', null, item.unit_cost, item.qty,
            r.receipt_date, 'PURCHASE_RECEIPT', r.id, item.expiry_date, r.created_by)
    RETURNING id INTO v_batch;

    UPDATE purchase_receipt_items SET batch_id = v_batch WHERE id = item.id;

    INSERT INTO stock_movements (batch_id, movement_kind, qty, from_location_id, to_location_id,
                                 ref_doc_type, ref_doc_id, created_by)
    VALUES (v_batch, 'IN_PURCHASE', item.qty, null, r.warehouse_id,
            'PURCHASE_RECEIPT', r.id, r.created_by);
  END LOOP;

  -- Trước-thuế = tổng giá vốn chưa VAT; VAT tính trên trước-thuế.
  -- vat_rate NULL (phiếu tạo trước 0036) = 0: hành vi cũ giữ nguyên.
  SELECT coalesce(sum(qty * unit_cost), 0) INTO v_before_tax
    FROM purchase_receipt_items WHERE receipt_id = p_receipt_id;
  v_rate := coalesce(r.vat_rate, 0);
  IF v_rate < 0 OR v_rate > 100 THEN
    RAISE EXCEPTION 'Thuế suất GTGT của phiếu % không hợp lệ: % phần trăm.', r.doc_code, v_rate;
  END IF;
  v_vat := round(v_before_tax * v_rate / 100, 2);
  v_total := v_before_tax + v_vat;

  UPDATE purchase_receipts
     SET status = 'CONFIRMED',
         total_amount = v_total,
         total_before_tax = v_before_tax,
         total_vat = v_vat
   WHERE id = p_receipt_id;

  -- Khoản phải trả mua hàng: 1 khoản cho cả phiếu, bằng tổng tiền ĐÃ
  -- GỒM VAT, kèm tách trước-thuế / VAT; hạn trả = ngày nhập + số ngày
  -- trả khi mua hàng của nhà cung cấp đó. Chỉ tạo khi tổng tiền > 0
  -- và chưa có khoản nào cho phiếu này.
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

-- ---------------------------------------------------------------------
-- Backfill 2 phiếu live (PN-2612-0001 / PN-2612-0002). Chỉ sửa khi
-- khoản phải trả chưa trả đồng nào (amount_paid = 0) và số tiền vẫn
-- đúng số cũ chưa VAT — chạy lại migration là no-op. Không động tới
-- unit_cost, lô, tồn kho.
--   1511 Kim Phúc:       5.200.000 + 416.000   = 5.616.000
--   7770 Ô Tô Hàn Quốc: 18.302.150 + 1.464.172 = 19.766.322
-- ---------------------------------------------------------------------
UPDATE public.purchase_receipts pr
   SET vat_rate = 8,
       total_before_tax = 5200000,
       total_vat = 416000,
       total_amount = 5616000,
       supplier_invoice_symbol = '1C26TKP',
       supplier_invoice_date = DATE '2026-11-27'
 WHERE pr.doc_code = 'PN-2612-0001'
   AND pr.status = 'CONFIRMED'
   AND EXISTS (
     SELECT 1 FROM public.supplier_payables sp
      WHERE sp.purchase_receipt_id = pr.id
        AND sp.source_kind = 'PURCHASE'
        AND sp.amount = 5200000
        AND sp.amount_paid = 0
   );

UPDATE public.supplier_payables sp
   SET amount = 5616000,
       amount_before_tax = 5200000,
       amount_vat = 416000
  FROM public.purchase_receipts pr
 WHERE sp.purchase_receipt_id = pr.id
   AND sp.source_kind = 'PURCHASE'
   AND pr.doc_code = 'PN-2612-0001'
   AND sp.amount = 5200000
   AND sp.amount_paid = 0;

UPDATE public.purchase_receipts pr
   SET vat_rate = 8,
       total_before_tax = 18302150,
       total_vat = 1464172,
       total_amount = 19766322,
       supplier_invoice_symbol = '1C26TOH',
       supplier_invoice_date = DATE '2026-11-28'
 WHERE pr.doc_code = 'PN-2612-0002'
   AND pr.status = 'CONFIRMED'
   AND EXISTS (
     SELECT 1 FROM public.supplier_payables sp
      WHERE sp.purchase_receipt_id = pr.id
        AND sp.source_kind = 'PURCHASE'
        AND sp.amount = 18302150
        AND sp.amount_paid = 0
   );

UPDATE public.supplier_payables sp
   SET amount = 19766322,
       amount_before_tax = 18302150,
       amount_vat = 1464172
  FROM public.purchase_receipts pr
 WHERE sp.purchase_receipt_id = pr.id
   AND sp.source_kind = 'PURCHASE'
   AND pr.doc_code = 'PN-2612-0002'
   AND sp.amount = 18302150
   AND sp.amount_paid = 0;

-- ---------------------------------------------------------------------
-- Kiểm chứng cuối migration.
-- ---------------------------------------------------------------------
DO $$
DECLARE
  v_cols integer;
  v_fn integer;
  v_bad integer;
BEGIN
  SELECT count(*) INTO v_cols
    FROM information_schema.columns
   WHERE table_schema = 'public'
     AND ((table_name = 'purchase_receipts'
           AND column_name IN ('vat_rate','total_before_tax','total_vat','supplier_invoice_symbol','supplier_invoice_date'))
       OR (table_name = 'supplier_payables'
           AND column_name IN ('amount_before_tax','amount_vat')));
  IF v_cols <> 7 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: thieu cot VAT 0036, dang co %/7.', v_cols;
  END IF;

  SELECT count(*) INTO v_fn FROM pg_proc
   WHERE proname = 'confirm_purchase_receipt' AND pronargs = 1;
  IF v_fn <> 1 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: confirm_purchase_receipt khong dung 1 ban, dang co %.', v_fn;
  END IF;

  -- Không còn khoản phải trả mua hàng nào có VAT mà tổng lệch tách cột.
  SELECT count(*) INTO v_bad FROM public.supplier_payables
   WHERE source_kind = 'PURCHASE'
     AND amount_vat IS NOT NULL
     AND amount <> coalesce(amount_before_tax, 0) + coalesce(amount_vat, 0);
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: % khoan phai tra mua hang lech tong VAT.', v_bad;
  END IF;

  RAISE NOTICE 'POST-CHECK | 0036 OK | 7 cot VAT moi, confirm_purchase_receipt 1 ban, backfill PN-2612-0001/0002 (chi khi chua tra, dung so cu)';
END $$;

COMMIT;

-- ---------------------------------------------------------------------
-- KIỂM TRA TRƯỚC KHI CHẠY LIVE (chỉ đọc, chạy trong SQL Editor):
-- Hai khoản phải trả chưa trả, đúng số cũ chưa VAT (kỳ vọng: 2 dòng):
--    select pr.doc_code, sp.amount, sp.amount_paid
--      from supplier_payables sp join purchase_receipts pr
--        on pr.id = sp.purchase_receipt_id
--     where pr.doc_code in ('PN-2612-0001','PN-2612-0002')
--       and sp.source_kind = 'PURCHASE';
-- Nếu amount_paid > 0 ở dòng nào thì DỪNG — backfill sẽ bỏ qua dòng
-- đó (WHERE amount_paid = 0) và phải xử lý tay, không chạy lại.
-- SAU KHI CHẠY: PN-2612-0001 phải trả 5.616.000 (VAT 416.000),
-- PN-2612-0002 phải trả 19.766.322 (VAT 1.464.172); tổng phải trả
-- mua hàng tăng 1.880.172đ; hoá đơn GTGT 54/55 và chứng từ bán
-- không đổi.
-- ---------------------------------------------------------------------
