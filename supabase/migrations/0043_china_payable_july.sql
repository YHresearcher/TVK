-- 0043_china_payable_july.sql
-- ---------------------------------------------------------------------
-- TẠO CÔNG NỢ ĐỢT 1 (THÁNG 07) CHO PHIẾU NHẬP PN-2610-0001 (Trung Quốc)
-- Quyết của chủ 10/12/2026: ghi thêm khoản trả đợt 1 ngày 01/07/2026,
-- sau khi đã ghi khoản trả đợt cuối 30/11/2026 ở migration 0042.
-- (Quyết trước đó "khoản tháng 07 kệ, không ghi" đã đổi: chủ yêu cầu
-- cân đối lại sổ sách cho khớp đúng số dư ngân hàng, gồm cả tháng 07.)
--
-- Bối cảnh (đã xác minh bằng SELECT trực tiếp trên live 10/12/2026):
-- - PN-2610-0001 (NCC Trung Quốc, ngày 01/09/2026, ĐÃ XÁC NHẬN, 46 dòng,
--   tổng dòng 3.976.827.135đ). Phiếu này xác nhận trước migration 0021
--   nên không tự sinh công nợ; lô nhập tháng 9 đi qua đường import
--   Excel USD nên càng không có công nợ.
-- - Migration 0042 đã tạo 1 công nợ cho phiếu này: 1.751.359.503đ
--   (đợt cuối 30/11/2026, hợp đồng SMS20260611M), đã trả đủ qua
--   PC-2612-0004 ngày 30/11/2026, trạng thái PAID, còn nợ 0đ.
-- - Khoản trả đợt 1: ngày 01/07/2026, 2.225.467.632đ — theo công thức
--   của chủ: tổng phiếu 3.976.827.135đ trừ khoản đã trả 1.751.359.503đ.
--   Hai đợt cộng lại đúng bằng tổng giá trị lô nhập theo app.
-- - Tổng dòng phiếu 3.976.827.135đ cao hơn 2 × 1.751.359.503đ =
--   3.502.719.006đ là 474.108.129đ; chủ giải thích số trong app là ước
--   tính của kế toán + chênh lệch tỉ giá hiện tại, quyết toán xong với
--   Trung Quốc là coi như xong.
--
-- SỬA: chèn đúng 1 dòng supplier_payables cho PN-2610-0001:
--   - source_kind = 'PURCHASE' (giống confirm_purchase_receipt 0021/0036)
--   - amount = amount_before_tax = 2.225.467.632đ, amount_vat = 0:
--     khoản trả là số tiền phải trả cho NCC; không có VAT đầu vào
--     riêng phải trả cho NCC này (VAT của lô nhập đã gộp vào giá vốn
--     theo đường import Excel USD — 0036 cố tình giữ nguyên quy tắc
--     đó). Bất biến 0036 amount = before_tax + VAT vẫn giữ.
--   - amount_paid = 0, status = 'UNPAID' (giá trị enum balance_status
--     của app cho khoản chưa trả, mặc định của bảng).
--   - business_line_id = Phụ tùng (tra theo code AUTO_PARTS, seed 0025),
--     giống ngành của phiếu nhập.
--   - due_date = 2026-07-01 (ngày trả đợt 1): công nợ được ghi nhận
--     thanh toán ngay trong ngày tạo nên không hiện quá hạn lâu.
--     LƯU Ý: phải ghi phiếu chi PC ngay sau khi chạy migration này.
--   - Chỉ chèn khi chưa có công nợ 2.225.467.632đ cho phiếu này —
--     chạy lại là no-op. Công nợ 0042 (1.751.359.503đ) KHÔNG chặn
--     việc chèn: 1 phiếu nhập có 2 công nợ (2 đợt trả) là đúng.
-- KHÔNG ĐỔI: lô hàng, phiếu nhập, dòng nhập, payments, công nợ 0042,
-- mọi khoản phải trả khác. Không cần sửa code app: trang Phải trả liệt
-- kê từng dòng supplier_payables (không gom theo phiếu, không so công
-- nợ với tổng phiếu), và form ghi nhận thanh toán
-- (recordPayablePaymentAction) chỉ cần 1 dòng công nợ để trừ tiền vào.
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
  v_receipt_total numeric(15,2);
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

  -- Chèn duy nhất 1 dòng đợt 1, chỉ khi chưa có công nợ 2.225.467.632đ
  -- cho phiếu này (công nợ 0042 ở số khác không chặn).
  INSERT INTO public.supplier_payables
    (supplier_id, source_kind, purchase_receipt_id,
     amount, amount_before_tax, amount_vat, amount_paid, status,
     business_line_id, due_date)
  SELECT v_supplier_id, 'PURCHASE', v_receipt_id,
         2225467632, 2225467632, 0, 0, 'UNPAID',
         v_line_id, DATE '2026-07-01'
   WHERE NOT EXISTS (
     SELECT 1 FROM public.supplier_payables sp
      WHERE sp.purchase_receipt_id = v_receipt_id
        AND sp.amount = 2225467632
   );

  -- Post-check 1: đúng 1 công nợ đợt 1 cho PN-2610-0001, đúng số tiền/
  -- tách cột/trạng thái/ngành/hạn trả (chạy lại migration cũng phải đạt
  -- — guard NOT EXISTS giữ nguyên 1 dòng).
  SELECT * INTO v_row FROM public.supplier_payables
   WHERE purchase_receipt_id = v_receipt_id
     AND amount = 2225467632;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: không tạo được công nợ đợt 1 cho PN-2610-0001.';
  END IF;
  IF (SELECT count(*) FROM public.supplier_payables
       WHERE purchase_receipt_id = v_receipt_id
         AND amount = 2225467632) <> 1 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: kỳ vọng đúng 1 công nợ 2.225.467.632đ cho PN-2610-0001.';
  END IF;
  IF v_row.amount <> 2225467632
     OR v_row.amount_before_tax <> 2225467632
     OR v_row.amount_vat <> 0
     OR v_row.amount_paid <> 0
     OR v_row.status <> 'UNPAID'
     OR v_row.source_kind <> 'PURCHASE'
     OR v_row.supplier_id <> v_supplier_id
     OR v_row.business_line_id <> v_line_id
     OR v_row.due_date <> DATE '2026-07-01' THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: công nợ đợt 1 PN-2610-0001 sai số tiền/trạng thái/ngành/hạn trả (amount=%, before_tax=%, vat=%, paid=%, status=%, kind=%, due=%).',
      v_row.amount, v_row.amount_before_tax, v_row.amount_vat, v_row.amount_paid,
      v_row.status, v_row.source_kind, v_row.due_date;
  END IF;

  -- Post-check 2: 2 công nợ của phiếu cộng lại đúng bằng tổng phiếu.
  SELECT coalesce(sum(amount), 0) INTO v_receipt_total
    FROM public.supplier_payables
   WHERE purchase_receipt_id = v_receipt_id;
  IF (SELECT count(*) FROM public.supplier_payables
       WHERE purchase_receipt_id = v_receipt_id) <> 2 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: kỳ vọng đúng 2 công nợ cho PN-2610-0001.';
  END IF;
  IF v_receipt_total <> 3976827135 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: tổng công nợ PN-2610-0001 = %, kỳ vọng 3.976.827.135đ.', v_receipt_total;
  END IF;

  -- Post-check 3: không dòng công nợ nào khác bị tạo thêm hay đổi số.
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

  -- Post-check 4: bất biến VAT 0036 vẫn giữ cho mọi khoản mua hàng.
  IF EXISTS (
    SELECT 1 FROM public.supplier_payables
     WHERE source_kind = 'PURCHASE'
       AND amount_vat IS NOT NULL
       AND amount <> coalesce(amount_before_tax, 0) + coalesce(amount_vat, 0)
  ) THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: có khoản phải trả mua hàng lệch tổng VAT.';
  END IF;

  RAISE NOTICE 'POST-CHECK | 0043 OK | 1 cong no PURCHASE dot 1 cho PN-2610-0001: 2.225.467.632đ (truoc thue 2.225.467.632, VAT 0), UNPAID, han 01/07/2026, nganh Phu tung | tong 2 dot = 3.976.827.135đ';
END $$;

COMMIT;

-- ---------------------------------------------------------------------
-- KIỂM TRA TRƯỚC KHI CHẠY LIVE (chỉ đọc, chạy trong SQL Editor):
--    select doc_code, amount, amount_paid, status, due_date
--      from supplier_payables sp
--      join purchase_receipts pr on pr.id = sp.purchase_receipt_id
--     where pr.doc_code = 'PN-2610-0001' order by amount;
-- Kỳ vọng trước khi chạy: 1 dòng (1.751.359.503, PAID, đã trả đủ qua
-- PC-2612-0004). SAU KHI CHẠY: 2 dòng, tổng 3.976.827.135đ; dòng mới
-- amount = 2.225.467.632, amount_paid = 0, status UNPAID,
-- due_date 2026-07-01.
-- NGAY SAU ĐÓ: vào trang Phải trả, ghi nhận thanh toán 2.225.467.632đ
-- ngày 01/07/2026, phương thức Chuyển khoản, quỹ Tài khoản ngân hàng
-- cho khoản này (phiếu PC) — khoản phải trả chuyển PAID, số dư quỹ
-- ngân hàng giảm đúng 2.225.467.632đ. Ghi đúng số: app KHÔNG chặn
-- trả thừa ở phiếu PC trực tiếp, gõ sai là sai luôn.
-- ---------------------------------------------------------------------
