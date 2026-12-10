-- 0039_receivable_buyer_repoint.sql
-- ---------------------------------------------------------------------
-- CHUYỂN CÔNG NỢ PHẢI THU NHỚT VỀ NGƯỜI MUA THẬT (chủ quyết 10/12/2026)
--
-- Nguyên tắc (chủ chốt 10/12/2026): kho Apeiron coi như kho TVK, hàng
-- bán ra là hàng TVK; người mua thật mới là bên nợ. Phiếu bán nhớt
-- trước đây ghi công nợ theo đối tác giữ kho (Apeiron) vì nhớt xuất từ
-- kho họ; HĐ GTGT đã sửa đúng người mua thật từ 0033 nhưng công nợ
-- thì chưa chuyển, nên sổ phải thu ghi Apeiron nợ TVK 168.700.000đ
-- trong khi Apeiron không nợ gì (TVK mới là bên nợ Apeiron — NCC nhớt).
--
-- SỬA: chỉ đổi partner_id trên 2 dòng phải thu CÒN NỢ (UNPAID, chưa
-- thu đồng nào) sang buyer_partner_id trên HĐ GTGT đã phát hành:
--   BH-2612-0001 (57.200.000đ)  -> Bia Sài Gòn (HĐ 54)
--   BH-2612-0003 (111.500.000đ) -> Âu Châu    (HĐ 57)
-- Người mua được suy ra từ HĐ GTGT (nối qua vat_invoice_lines ->
-- sales_document_lines -> sales_documents), không ghi cứng UUID.
--
-- KHÔNG ĐỔI: phiếu bán (partner_id vẫn Apeiron = kho xuất hàng), ngày
-- đến hạn, số tiền, trạng thái; dòng đã thu đủ BH-2612-0002
-- (166.500.000đ, PAID, PT-2612-0001 ngày 04/12) giữ nguyên để không
-- động lịch sử thu tiền. Tổng phải thu toàn hệ thống không đổi.
-- ---------------------------------------------------------------------
BEGIN;

DO $$
DECLARE
  v_apeiron uuid := '2e79b361-ebdf-4042-94d7-c10f6ae7e5d6'; -- Apeiron, xác minh live 10/12/2026
  v_rows integer;
  v_buyers integer;
  v_total_before numeric(15,2);
  v_total_after numeric(15,2);
  v_moved integer;
  v_off integer;
BEGIN
  -- Pre-check 1: đúng 2 dòng nợ còn nợ, đang đứng tên Apeiron, có HĐ
  -- GTGT với người mua khác Apeiron.
  SELECT count(DISTINCT r.id) INTO v_rows
  FROM public.partner_receivables r
  JOIN public.sales_documents d ON d.id = r.source_document_id
  JOIN public.sales_document_lines l ON l.document_id = d.id
  JOIN public.vat_invoice_lines vil ON vil.sales_document_line_id = l.id AND vil.is_active
  JOIN public.vat_invoices v ON v.id = vil.vat_invoice_id
  WHERE d.doc_code IN ('BH-2612-0001', 'BH-2612-0003')
    AND r.partner_id = v_apeiron
    AND r.status = 'UNPAID' AND r.amount_paid = 0
    AND v.buyer_partner_id IS NOT NULL
    AND v.buyer_partner_id <> v_apeiron;
  IF v_rows <> 2 THEN
    RAISE EXCEPTION 'PRE-CHECK FAIL: kỳ vọng 2 dòng nợ Apeiron còn nợ (BH-2612-0001/0003), đang có %.', v_rows;
  END IF;

  -- Pre-check 2: mỗi phiếu chỉ gắn đúng 1 người mua trên HĐ GTGT
  -- (tránh đổi lung tung nếu 1 phiếu nằm trên 2 hoá đơn khác người mua).
  SELECT count(*) INTO v_buyers
  FROM (
    SELECT d.doc_code, count(DISTINCT v.buyer_partner_id) AS n
    FROM public.sales_documents d
    JOIN public.sales_document_lines l ON l.document_id = d.id
    JOIN public.vat_invoice_lines vil ON vil.sales_document_line_id = l.id AND vil.is_active
    JOIN public.vat_invoices v ON v.id = vil.vat_invoice_id
    WHERE d.doc_code IN ('BH-2612-0001', 'BH-2612-0003')
    GROUP BY d.doc_code
  ) s
  WHERE s.n <> 1;
  IF v_buyers <> 0 THEN
    RAISE EXCEPTION 'PRE-CHECK FAIL: có phiếu gắn hơn 1 người mua trên HĐ GTGT.';
  END IF;

  SELECT coalesce(sum(amount - amount_paid), 0) INTO v_total_before
  FROM public.partner_receivables WHERE status <> 'PAID';

  -- Chuyển 2 dòng nợ sang tên người mua thật trên HĐ GTGT.
  UPDATE public.partner_receivables r
  SET partner_id = v.buyer_partner_id
  FROM public.sales_documents d
  JOIN public.sales_document_lines l ON l.document_id = d.id
  JOIN public.vat_invoice_lines vil ON vil.sales_document_line_id = l.id AND vil.is_active
  JOIN public.vat_invoices v ON v.id = vil.vat_invoice_id
  WHERE r.source_document_id = d.id
    AND d.doc_code IN ('BH-2612-0001', 'BH-2612-0003')
    AND r.partner_id = v_apeiron
    AND r.status = 'UNPAID' AND r.amount_paid = 0
    AND v.buyer_partner_id IS NOT NULL
    AND v.buyer_partner_id <> v_apeiron;

  -- Post-check 1: đúng 2 dòng đã chuyển sang người mua trên HĐ GTGT.
  SELECT count(DISTINCT r.id) INTO v_moved
  FROM public.partner_receivables r
  JOIN public.sales_documents d ON d.id = r.source_document_id
  JOIN public.sales_document_lines l ON l.document_id = d.id
  JOIN public.vat_invoice_lines vil ON vil.sales_document_line_id = l.id AND vil.is_active
  JOIN public.vat_invoices v ON v.id = vil.vat_invoice_id
  WHERE d.doc_code IN ('BH-2612-0001', 'BH-2612-0003')
    AND r.partner_id = v.buyer_partner_id;
  IF v_moved <> 2 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: kỳ vọng 2 dòng nợ đã về người mua thật, đang có %.', v_moved;
  END IF;

  -- Post-check 2: dòng đã thu đủ BH-2612-0002 vẫn đứng tên Apeiron, PAID.
  PERFORM 1
  FROM public.partner_receivables r
  JOIN public.sales_documents d ON d.id = r.source_document_id
  WHERE d.doc_code = 'BH-2612-0002'
    AND r.partner_id = v_apeiron
    AND r.status = 'PAID' AND r.amount_paid = r.amount;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: dòng BH-2612-0002 (đã thu đủ) bị đổi — phải giữ nguyên.';
  END IF;

  -- Post-check 3: tổng phải thu còn nợ toàn hệ thống không đổi.
  SELECT coalesce(sum(amount - amount_paid), 0) INTO v_total_after
  FROM public.partner_receivables WHERE status <> 'PAID';
  IF v_total_after <> v_total_before THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: tổng phải thu đổi từ % thành % — chỉ được đổi tên, không đổi tiền.', v_total_before, v_total_after;
  END IF;

  -- Post-check 4: chỉ đúng 2 dòng nợ trong hệ thống có tên khác đối tác
  -- trên phiếu bán (chính 2 dòng vừa chuyển, không còn dòng lệch nào khác).
  SELECT count(*) INTO v_off
  FROM public.partner_receivables r
  JOIN public.sales_documents d ON d.id = r.source_document_id
  WHERE r.partner_id <> d.partner_id;
  IF v_off <> 2 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: kỳ vọng đúng 2 dòng nợ lệch tên phiếu bán, đang có %.', v_off;
  END IF;

  RAISE NOTICE 'POST-CHECK | 0039 OK | BH-2612-0001 -> Bia Sài Gòn, BH-2612-0003 -> Âu Châu, BH-2612-0002 giữ nguyên, tổng phải thu không đổi (%)', v_total_after;
END $$;

COMMIT;
