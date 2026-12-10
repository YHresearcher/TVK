-- 0041_vat_invoice_buyer_same_as_holder_for_parts.sql
-- ---------------------------------------------------------------------
-- CHO PHÉP NGƯỜI MUA TRÙNG ĐỐI TÁC TRÊN CHỨNG TỪ KHI NGÀNH LÀ PHỤ TÙNG
-- (5 hoá đơn giấy HĐ 36/43/52/53/51 ghi không được trên live, cùng lỗi
-- server Digest 1724737466 — tái hiện cục bộ: xem /tmp/tvk0041).
--
-- Vấn đề: kiểm tra 0034 bắt người mua trên hoá đơn PHẢI KHÁC đối tác
-- trên chứng từ. Đúng với nhớt (đối tác trên chứng từ là Apeiron giữ
-- kho, người mua thật khác), nhưng SAI với phụ tùng bán trực tiếp:
-- ở đó đối tác trên chứng từ CHÍNH LÀ khách mua (Âu Châu mua
-- BH-2610-0001/2611-0001/2611-0002/2611-0004; Quốc Huy mua BH-2611-0003),
-- nên hoá đơn nào cũng có buyer = holder và đều bị chặn.
--
-- SỬA: nới kiểm tra 0034 theo ngành của hoá đơn (v_line đã phân giải
-- trước đó, đúng 1 ngành):
--   - Phụ tùng (AUTO_PARTS): buyer TRÙNG đối tác trên chứng từ ĐƯỢC.
--   - Dầu nhớt (OIL): giữ nguyên 0034 — buyer trùng Apeiron vẫn bị
--     chặn (hàng rào chống lặp lỗi gốc HĐ 54/55).
--   - Buyer NULL vẫn bị chặn như 0034 (không đổi).
-- KHÔNG ĐỔI: chữ ký hàm (7 tham số), mọi kiểm tra khác, cách tính
-- trước-thuế/VAT/tổng tiền, khối tự chuyển nợ về người mua (0040).
-- Tra mã ngành theo code (seed 0025), không ghi cứng UUID.
-- ---------------------------------------------------------------------
BEGIN;

CREATE OR REPLACE FUNCTION public.create_vat_invoice(
  p_partner_id uuid,
  p_invoice_no text,
  p_symbol text,
  p_invoice_date date,
  p_provider text,
  p_line_ids uuid[],
  p_buyer_partner_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role text;
  v_invoice uuid;
  v_count integer;
  v_distinct integer;
  v_bad integer;
  v_line uuid;
  v_line_count integer;
  v_before_tax numeric(15,2);
  v_vat numeric(15,2);
  v_total numeric(15,2);
BEGIN
  v_role := public.current_app_role();
  IF v_role NOT IN ('OWNER', 'ACCOUNTING') THEN
    RAISE EXCEPTION 'Chỉ Chủ cửa hàng hoặc Kế toán mới được ghi nhận hoá đơn GTGT.';
  END IF;

  IF p_line_ids IS NULL OR array_length(p_line_ids, 1) IS NULL THEN
    RAISE EXCEPTION 'Chưa chọn dòng chứng từ nào để ghi nhận hoá đơn.';
  END IF;

  SELECT count(*) INTO v_count FROM (SELECT unnest(p_line_ids) AS id) s;
  SELECT count(*) INTO v_distinct FROM (SELECT DISTINCT unnest(p_line_ids) AS id) s;
  IF v_count <> v_distinct THEN
    RAISE EXCEPTION 'Danh sách dòng chứng từ có dòng bị trùng.';
  END IF;

  -- Khóa các dòng chứng từ (chống hai phiên cùng ghi nhận một dòng).
  PERFORM 1 FROM public.sales_document_lines
   WHERE id = ANY(p_line_ids) ORDER BY id FOR UPDATE;

  SELECT count(*) INTO v_count
    FROM public.sales_document_lines
   WHERE id = ANY(p_line_ids);
  IF v_count <> array_length(p_line_ids, 1) THEN
    RAISE EXCEPTION 'Có dòng chứng từ không tồn tại.';
  END IF;

  SELECT count(*) INTO v_bad
    FROM public.sales_document_lines l
    JOIN public.sales_documents d ON d.id = l.document_id
   WHERE l.id = ANY(p_line_ids)
     AND (d.status <> 'CONFIRMED' OR d.partner_id IS DISTINCT FROM p_partner_id);
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'Chỉ ghi nhận được dòng của chứng từ ĐÃ XÁC NHẬN và cùng một đối tác.';
  END IF;

  SELECT count(*) INTO v_bad
    FROM public.vat_invoice_lines
   WHERE sales_document_line_id = ANY(p_line_ids) AND is_active;
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'Đã có dòng chứng từ trong danh sách đã được ghi nhận hoá đơn trước đó.';
  END IF;

  -- (P4b) Ngành của dòng phân giải qua sản phẩm.
  SELECT count(*) INTO v_bad
    FROM public.sales_document_lines l
    JOIN public.products p ON p.id = l.product_id
   WHERE l.id = ANY(p_line_ids) AND p.business_line_id IS NULL;
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'Có dòng chứng từ thuộc sản phẩm chưa phân loại ngành — phân loại sản phẩm trước khi ghi nhận hoá đơn.';
  END IF;

  SELECT count(DISTINCT p.business_line_id) INTO v_line_count
    FROM public.sales_document_lines l
    JOIN public.products p ON p.id = l.product_id
   WHERE l.id = ANY(p_line_ids);
  IF v_line_count <> 1 THEN
    RAISE EXCEPTION 'Một hoá đơn GTGT chỉ được ghi cho một ngành (Dầu nhớt hoặc Phụ tùng). Tách hoá đơn theo ngành.';
  END IF;
  SELECT p.business_line_id INTO v_line
    FROM public.sales_document_lines l
    JOIN public.products p ON p.id = l.product_id
   WHERE l.id = ANY(p_line_ids) LIMIT 1;

  IF NOT public.user_can_access_business_line(auth.uid(), v_line) THEN
    RAISE EXCEPTION 'Tài khoản không có quyền trên ngành của các dòng chứng từ này.';
  END IF;

  -- Giảm giá đầu chứng từ không được vượt tổng tiền hàng.
  SELECT count(*) INTO v_bad
    FROM public.sales_documents d
   WHERE d.id IN (SELECT DISTINCT document_id FROM public.sales_document_lines WHERE id = ANY(p_line_ids))
     AND d.discount_amount > (SELECT coalesce(sum(line_total), 0) FROM public.sales_document_lines WHERE document_id = d.id);
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'Giảm giá của chứng từ vượt tổng tiền hàng — kiểm tra lại chứng từ gốc.';
  END IF;

  -- (0033) Người mua thật trên hoá đơn có thể khác đối tác giữ kho
  -- trên chứng từ (vd Apeiron giữ kho, Bia Sài Gòn là người mua).
  -- Bước kiểm tra đối tác giữ kho ở trên giữ nguyên — chỉ thêm
  -- người mua, không nới lỏng kiểm tra chứng từ.
  IF p_buyer_partner_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.partners WHERE id = p_buyer_partner_id
  ) THEN
    RAISE EXCEPTION 'Người mua trên hoá đơn không tồn tại.';
  END IF;

  -- (0041) Người mua là bắt buộc. Người mua TRÙNG đối tác trên chứng
  -- từ chỉ được khi ngành là Phụ tùng: bán phụ tùng trực tiếp thì đối
  -- tác trên chứng từ CHÍNH LÀ khách mua, không có đối tác giữ kho
  -- riêng — bắt buyer khác holder là sai (đúng lỗi HĐ 36/43/52/53/51).
  -- Ngành Dầu nhớt giữ nguyên kiểm tra 0034: nhớt bán từ kho Apeiron,
  -- đối tác trên chứng từ là Apeiron (kho giữ hàng), người mua phải
  -- khác Apeiron để không lặp lỗi gốc HĐ 54/55. Buyer NULL vẫn bị
  -- chặn như 0034 (KHÔNG đặt NOT NULL lên cột buyer_partner_id:
  -- hoá đơn đã huỷ HD-821958 (02/12/2026) đang có buyer NULL).
  -- Tra mã ngành theo code (seed 0025), không ghi cứng UUID; nếu
  -- dòng AUTO_PARTS thiếu thì IS DISTINCT FROM NULL -> chặn
  -- (fail-closed). v_line đã phân giải ở trên (đúng 1 ngành).
  IF p_buyer_partner_id IS NULL THEN
    RAISE EXCEPTION 'Người mua trên hoá đơn là bắt buộc.';
  END IF;
  IF p_buyer_partner_id = p_partner_id
     AND v_line IS DISTINCT FROM (SELECT id FROM public.business_lines WHERE code = 'AUTO_PARTS')
  THEN
    RAISE EXCEPTION 'Người mua trên hoá đơn phải khác đối tác giữ kho.';
  END IF;

  -- Chia giảm giá xuống từng dòng + tách VAT 8% (bảng tạm theo giao dịch).
  DROP TABLE IF EXISTS _vat_line_calc;
  CREATE TEMP TABLE _vat_line_calc (
    line_id uuid PRIMARY KEY,
    discount_share numeric(15,2) NOT NULL DEFAULT 0,
    base numeric(15,2) NOT NULL,
    before_tax numeric(15,2) NOT NULL,
    vat numeric(15,2) NOT NULL
  ) ON COMMIT DROP;

  INSERT INTO _vat_line_calc (line_id, discount_share, base, before_tax, vat)
  WITH target_docs AS (
    SELECT DISTINCT l.document_id
      FROM public.sales_document_lines l WHERE l.id = ANY(p_line_ids)
  ),
  doc_lines AS (
    SELECT l.id, l.document_id, l.line_total, d.discount_amount,
           sum(l.line_total) OVER (PARTITION BY l.document_id) AS doc_subtotal
      FROM public.sales_document_lines l
      JOIN public.sales_documents d ON d.id = l.document_id
     WHERE l.document_id IN (SELECT document_id FROM target_docs)
  ),
  floor_shares AS (
    SELECT id, document_id, line_total, discount_amount, doc_subtotal,
           CASE WHEN coalesce(discount_amount, 0) = 0 OR doc_subtotal = 0 THEN 0::numeric(15,2)
                ELSE floor(coalesce(discount_amount, 0) * line_total / doc_subtotal * 100) / 100
           END AS floor_share,
           row_number() OVER (PARTITION BY document_id ORDER BY line_total DESC, id) AS rn
      FROM doc_lines
  ),
  shares AS (
    SELECT id,
           CASE WHEN rn = 1
                THEN coalesce(discount_amount, 0) - (sum(floor_share) OVER (PARTITION BY document_id) - floor_share)
                ELSE floor_share END AS discount_share
      FROM floor_shares
  )
  SELECT s.id, s.discount_share,
         l.line_total - s.discount_share,
         round((l.line_total - s.discount_share) / 1.08, 2),
         (l.line_total - s.discount_share) - round((l.line_total - s.discount_share) / 1.08, 2)
    FROM shares s
    JOIN public.sales_document_lines l ON l.id = s.id
   WHERE s.id = ANY(p_line_ids);

  SELECT count(*) INTO v_bad FROM _vat_line_calc WHERE base < 0;
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'Phần giảm giá chia xuống dòng vượt tiền hàng của dòng — kiểm tra lại chứng từ gốc.';
  END IF;

  SELECT coalesce(sum(before_tax), 0), coalesce(sum(vat), 0), coalesce(sum(base), 0)
    INTO v_before_tax, v_vat, v_total
    FROM _vat_line_calc;

  INSERT INTO public.vat_invoices
    (invoice_no, symbol, invoice_date, provider, partner_id, buyer_partner_id, total_amount, total_before_tax, total_vat, business_line_id, status)
  VALUES
    (p_invoice_no, p_symbol, p_invoice_date, p_provider, p_partner_id, p_buyer_partner_id, v_total, v_before_tax, v_vat, v_line, 'ISSUED')
  RETURNING id INTO v_invoice;

  INSERT INTO public.vat_invoice_lines
    (vat_invoice_id, sales_document_line_id, line_no, amount, vat_rate, discount_amount, amount_before_tax, vat_amount, amount_including_tax)
  SELECT v_invoice, c.line_id, row_number() OVER (ORDER BY u.ord),
         c.base, 8.00, c.discount_share, c.before_tax, c.vat, c.base
    FROM _vat_line_calc c
    JOIN unnest(p_line_ids) WITH ORDINALITY AS u(id, ord) ON u.id = c.line_id;

  UPDATE public.allocation_lines
     SET invoice_status = 'INVOICED'
   WHERE id IN (
     SELECT allocation_line_id FROM public.sales_document_lines
      WHERE id = ANY(p_line_ids)
   );

  -- (0040) Công nợ phải thu theo người mua thật: hoá đơn này vừa ghi
  -- người mua (p_buyer_partner_id) thì các khoản phải thu CÒN NỢ của
  -- các chứng từ BÁN (BH) trong hoá đơn chuyển sang tên người mua.
  -- Chỉ chuyển dòng UNPAID và chưa thu đồng nào (amount_paid = 0) để
  -- không động tới khoản đã thu/đang thu; không đổi số tiền, hạn trả.
  -- Chứng từ KG (ký gửi) không chuyển — phần ký gửi không phải nợ
  -- của người mua trên hoá đơn. Phiếu bán vẫn giữ đối tác giữ kho
  -- làm kho xuất hàng (nguyên tắc 10/12: kho Apeiron coi như kho TVK,
  -- hàng bán ra là hàng TVK; người mua thật mới là bên nợ).
  UPDATE public.partner_receivables r
     SET partner_id = p_buyer_partner_id
    FROM public.sales_documents d
   WHERE r.source_document_id = d.id
     AND d.id IN (SELECT DISTINCT document_id FROM public.sales_document_lines WHERE id = ANY(p_line_ids))
     AND d.doc_kind = 'BH'
     AND r.partner_id <> p_buyer_partner_id
     AND r.status = 'UNPAID' AND r.amount_paid = 0;

  RETURN v_invoice;
END;
$$;
REVOKE ALL ON FUNCTION public.create_vat_invoice(uuid, text, text, date, text, uuid[], uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_vat_invoice(uuid, text, text, date, text, uuid[], uuid) TO authenticated;

-- ---------------------------------------------------------------------
-- Kiểm chứng cuối migration.
-- ---------------------------------------------------------------------
DO $$
DECLARE
  v_args integer;
  v_def text;
  v_off integer;
BEGIN
  SELECT count(*) INTO v_args FROM pg_proc
   WHERE proname = 'create_vat_invoice'
     AND pg_get_function_arguments(oid) LIKE '%p_buyer_partner_id%';
  IF v_args <> 1 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: create_vat_invoice bản có p_buyer_partner_id không đúng 1 bản, đang có %.', v_args;
  END IF;
  SELECT pg_get_functiondef(oid) INTO v_def FROM pg_proc
   WHERE proname = 'create_vat_invoice'
     AND pg_get_function_arguments(oid) LIKE '%p_buyer_partner_id%';
  IF v_def NOT LIKE '%Người mua trên hoá đơn là bắt buộc.%' THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: thiếu kiểm tra buyer bắt buộc (0034).';
  END IF;
  IF v_def NOT LIKE '%Người mua trên hoá đơn phải khác đối tác giữ kho.%' THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: thiếu kiểm tra buyer khác đối tác giữ kho (0034).';
  END IF;
  IF v_def NOT LIKE '%AUTO_PARTS%' THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: thiếu ngoại lệ Phụ tùng cho buyer trùng đối tác trên chứng từ (0041).';
  END IF;
  IF v_def NOT LIKE '%IS DISTINCT FROM (SELECT id FROM public.business_lines WHERE code = ''AUTO_PARTS'')%' THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: ngoại lệ Phụ tùng không tra mã ngành theo code (0041).';
  END IF;
  IF v_def NOT LIKE '%SET partner_id = p_buyer_partner_id%' THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: thiếu khối tự chuyển nợ về người mua (0040).';
  END IF;
  -- Không dòng nợ cũ nào bị đổi bởi riêng việc thay hàm (hàm mới chỉ
  -- chạy khi xuất hoá đơn mới): vẫn đúng 2 dòng lệch tên từ 0039.
  SELECT count(*) INTO v_off
  FROM public.partner_receivables r
  JOIN public.sales_documents d ON d.id = r.source_document_id
  WHERE r.partner_id <> d.partner_id;
  IF v_off <> 2 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: kỳ vọng đúng 2 dòng nợ lệch tên phiếu bán (từ 0039), đang có %.', v_off;
  END IF;
  RAISE NOTICE 'POST-CHECK | 0041 OK | buyer trung holder duoc khi Phu tung, Dau nhot giu 0034, 0040 giu nguyen';
END $$;

COMMIT;

-- ---------------------------------------------------------------------
-- KIỂM TRA TRƯỚC KHI CHẠY LIVE (chỉ đọc, chạy trong SQL Editor):
--    select pg_get_functiondef(oid) like '%AUTO_PARTS%' as has_0041
--      from pg_proc where proname = 'create_vat_invoice';
-- Kỳ vọng trước khi chạy: 1 dòng, has_0041 = false.
-- SAU KHI CHẠY: has_0041 = true, hàm vẫn là 1 bản 7 tham số duy nhất,
-- và số dòng nợ lệch tên phiếu bán vẫn đúng 2 (từ 0039, không đổi).
-- LƯU Ý: 5 hoá đơn HĐ 36/43/52/53/51 đã thử ghi trên live và đều lỗi
-- Digest 1724737466 vì buyer = đối tác trên chứng từ; sau 0041, ghi
-- lại 5 hoá đơn đó là lần kiểm chứng thực tế — đối chiếu từng hoá đơn
-- (trước thuế/VAT/tổng) và sổ phải thu sau khi xuất.
-- ---------------------------------------------------------------------
