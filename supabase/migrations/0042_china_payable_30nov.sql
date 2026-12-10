-- 0042_china_payable_30nov.sql
-- ---------------------------------------------------------------------
-- TẠO CÔNG NỢ CÒN THIẾU CHO PHIẾU NHẬP PN-2610-0001 (Trung Quốc)
-- Quyết của chủ 10/12/2026: chỉ ghi khoản trả ngày 30/11/2026, khoản
-- trả trước tháng 07 KHÔNG ghi vào app.
--
-- Bối cảnh (đã xác minh bằng SELECT trực tiếp trên live 10/12/2026):
-- - PN-2610-0001 (NCC Trung Quốc, ngày 01/09/2026, ĐÃ XÁC NHẬN, 46 dòng,
--   tổng dòng 3.976.827.135đ) KHÔNG có khoản phải trả nào trong app, và
--   không có khoản phải trả nào cho NCC Trung Quốc. Phiếu này xác nhận
--   trước migration 0021 nên không tự sinh công nợ (0021 nói rõ: phiếu
--   cũ đã xác nhận KHÔNG tự sinh khoản phải trả ngược); lô nhập tháng 9
--   đi qua đường import Excel USD nên càng không có công nợ.
-- - Khoản trả 30/11/2026: 1.751.359.503đ (67.450,78 USD × 25.965, hợp
--   đồng SMS20260611M, đợt cuối) không có công nợ để trừ vào, và bảng
--   payments cũng không có dòng nào bằng số này.
-- - Tổng dòng phiếu 3.976.827.135đ cao hơn 2 × 1.751.359.503đ =
--   3.502.719.006đ là 474.108.129đ; chủ giải thích số trong app là ước
--   tính của kế toán + chênh lệch tỉ giá hiện tại, quyết toán xong với
--   Trung Quốc là coi như xong. Vì vậy công nợ tạo ở đây KHÔNG phải
--   tổng phiếu 3.976.827.135đ mà đúng bằng khoản trả 30/11.
--
-- SỬA: chèn đúng 1 dòng supplier_payables cho PN-2610-0001:
--   - source_kind = 'PURCHASE' (giống confirm_purchase_receipt 0021/0036)
--   - amount = amount_before_tax = 1.751.359.503đ, amount_vat = 0:
--     khoản trả là số tiền USD quy đổi phải trả cho NCC; không có VAT
--     đầu vào riêng phải trả cho NCC này (VAT của lô nhập đã gộp vào
--     giá vốn theo đường import Excel USD — 0036 cố tình giữ nguyên
--     quy tắc đó). Bất biến 0036 amount = before_tax + VAT vẫn giữ.
--   - amount_paid = 0, status = 'UNPAID' (giá trị enum balance_status
--     của app cho khoản chưa trả, mặc định của bảng).
--   - business_line_id = Phụ tùng (tra theo code AUTO_PARTS, seed 0025),
--     giống ngành của phiếu nhập.
--   - due_date = 2026-11-30 (ngày trả): công nợ được ghi nhận thanh
--     toán ngay trong ngày tạo nên không bao giờ hiện quá hạn. LƯU Ý:
--     phải ghi phiếu chi PC ngay sau khi chạy migration này; để khoản
--     này ở UNPAID qua ngày 30/11 thì app sẽ tính là quá hạn.
--   - Chỉ chèn khi chưa có công nợ cho phiếu này — chạy lại là no-op.
-- KHÔNG ĐỔI: lô hàng, phiếu nhập, dòng nhập, payments, mọi khoản phải
-- trả khác. Không cần sửa code app: trang Phải trả liệt kê bảng
-- supplier_payables, và form ghi nhận thanh toán (recordPayablePaymentAction)
-- chỉ cần 1 dòng công nợ để trừ tiền vào.
-- ---------------------------------------------------------------------
BEGIN;

DO $$
DECLARE
  v_receipt_id uuid;
  v_supplier_id uuid;
  v_supplier_name text;
  v_receipt_status doc_status;
  v_line_id uuid;
  v_pay_before integer;
  v_amt_before numeric(15,2);
  v_paid_before numeric(15,2);
  v_pay_after integer;
  v_amt_after numeric(15,2);
  v_paid_after numeric(15,2);
  v_row record;
BEGIN
  -- Pre-check: phiếu phải tồn tại, đã xác nhận, đúng NCC Trung Quốc.
  SELECT id, supplier_id, status INTO v_receipt_id, v_supplier_id, v_receipt_status
    FROM public.purchase_receipts WHERE doc_code = 'PN-2610-0001';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PRE-CHECK FAIL: không tìm thấy phiếu nhập PN-2610-0001.';
  END IF;
  IF v_receipt_status <> 'CONFIRMED' THEN
    RAISE EXCEPTION 'PRE-CHECK FAIL: PN-2610-0001 chưa xác nhận (trạng thái %), không tạo công nợ.', v_receipt_status;
  END IF;
  SELECT name INTO v_supplier_name FROM public.suppliers WHERE id = v_supplier_id;
  IF v_supplier_name IS DISTINCT FROM 'Trung Quốc' THEN
    RAISE EXCEPTION 'PRE-CHECK FAIL: NCC của PN-2610-0001 là %, kỳ vọng Trung Quốc.', v_supplier_name;
  END IF;
  SELECT id INTO v_line_id FROM public.business_lines WHERE code = 'AUTO_PARTS';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PRE-CHECK FAIL: không tìm thấy ngành AUTO_PARTS.';
  END IF;

  -- Chụp tổng các khoản phải trả KHÁC (để chứng minh migration này không
  -- động vào chúng): số dòng + tổng tiền + tổng đã trả.
  SELECT count(*), coalesce(sum(amount), 0), coalesce(sum(amount_paid), 0)
    INTO v_pay_before, v_amt_before, v_paid_before
    FROM public.supplier_payables
   WHERE purchase_receipt_id IS DISTINCT FROM v_receipt_id;

  -- Chèn duy nhất 1 dòng, chỉ khi chưa có công nợ cho phiếu này.
  INSERT INTO public.supplier_payables
    (supplier_id, source_kind, purchase_receipt_id,
     amount, amount_before_tax, amount_vat, amount_paid, status,
     business_line_id, due_date)
  SELECT v_supplier_id, 'PURCHASE', v_receipt_id,
         1751359503, 1751359503, 0, 0, 'UNPAID',
         v_line_id, DATE '2026-11-30'
   WHERE NOT EXISTS (
     SELECT 1 FROM public.supplier_payables sp
      WHERE sp.purchase_receipt_id = v_receipt_id
   );

  -- Post-check 1: đúng 1 công nợ cho PN-2610-0001, đúng số tiền/tách cột/
  -- trạng thái/ngành/hạn trả (chạy lại migration cũng phải đạt — guard
  -- NOT EXISTS giữ nguyên 1 dòng).
  SELECT * INTO v_row FROM public.supplier_payables
   WHERE purchase_receipt_id = v_receipt_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: không tạo được công nợ cho PN-2610-0001.';
  END IF;
  IF (SELECT count(*) FROM public.supplier_payables
       WHERE purchase_receipt_id = v_receipt_id) <> 1 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: kỳ vọng đúng 1 công nợ cho PN-2610-0001.';
  END IF;
  IF v_row.amount <> 1751359503
     OR v_row.amount_before_tax <> 1751359503
     OR v_row.amount_vat <> 0
     OR v_row.amount_paid <> 0
     OR v_row.status <> 'UNPAID'
     OR v_row.source_kind <> 'PURCHASE'
     OR v_row.supplier_id <> v_supplier_id
     OR v_row.business_line_id <> v_line_id
     OR v_row.due_date <> DATE '2026-11-30' THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: công nợ PN-2610-0001 sai số tiền/trạng thái/ngành/hạn trả (amount=%, before_tax=%, vat=%, paid=%, status=%, kind=%, due=%).',
      v_row.amount, v_row.amount_before_tax, v_row.amount_vat, v_row.amount_paid,
      v_row.status, v_row.source_kind, v_row.due_date;
  END IF;

  -- Post-check 2: không dòng công nợ nào khác bị tạo thêm hay đổi số.
  SELECT count(*), coalesce(sum(amount), 0), coalesce(sum(amount_paid), 0)
    INTO v_pay_after, v_amt_after, v_paid_after
    FROM public.supplier_payables
   WHERE purchase_receipt_id IS DISTINCT FROM v_receipt_id;
  IF v_pay_after <> v_pay_before
     OR v_amt_after <> v_amt_before
     OR v_paid_after <> v_paid_before THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: có khoản phải trả khác bị đổi (dòng % -> %, tổng tiền % -> %, đã trả % -> %).',
      v_pay_before, v_pay_after, v_amt_before, v_amt_after, v_paid_before, v_paid_after;
  END IF;

  -- Post-check 3: bất biến VAT 0036 vẫn giữ cho mọi khoản mua hàng.
  IF EXISTS (
    SELECT 1 FROM public.supplier_payables
     WHERE source_kind = 'PURCHASE'
       AND amount_vat IS NOT NULL
       AND amount <> coalesce(amount_before_tax, 0) + coalesce(amount_vat, 0)
  ) THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: có khoản phải trả mua hàng lệch tổng VAT.';
  END IF;

  RAISE NOTICE 'POST-CHECK | 0042 OK | 1 cong no PURCHASE cho PN-2610-0001: 1.751.359.503đ (truoc thue 1.751.359.503, VAT 0), UNPAID, han 30/11/2026, nganh Phu tung';
END $$;

COMMIT;

-- ---------------------------------------------------------------------
-- KIỂM TRA TRƯỚC KHI CHẠY LIVE (chỉ đọc, chạy trong SQL Editor):
--    select count(*) as payables_for_pn26100001
--      from supplier_payables
--     where purchase_receipt_id = (select id from purchase_receipts
--                                   where doc_code = 'PN-2610-0001');
-- Kỳ vọng trước khi chạy: 0 dòng. SAU KHI CHẠY: đúng 1 dòng, amount =
-- 1.751.359.503, amount_paid = 0, status UNPAID, due_date 2026-11-30.
-- NGAY SAU ĐÓ: vào trang Phải trả, ghi nhận thanh toán 1.751.359.503đ
-- ngày 30/11/2026, phương thức Chuyển khoản, quỹ Tài khoản ngân hàng
-- cho khoản này (phiếu PC) — khoản phải trả chuyển PAID, số dư quỹ
-- ngân hàng giảm đúng 1.751.359.503đ. Khoản trả tháng 07 KHÔNG ghi.
-- ---------------------------------------------------------------------
