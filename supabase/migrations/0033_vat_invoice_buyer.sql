-- 0033_vat_invoice_buyer.sql
-- ---------------------------------------------------------------------
-- LỖI GỐC (phát hiện 02/12/2026 khi ghi HĐ GTGT 54/55, 223.700.000đ):
-- create_vat_invoice (0029) bắt đối tác trên hoá đơn phải trùng đúng
-- đối tác trên chứng từ bán. Chứng từ BH-2612-0001/0002 mang đối tác
-- Apeiron (đối tác GIỮ KHO), nhưng người mua thật là Bia Sài Gòn /
-- Âu Châu, và vat_invoices không có khái niệm người mua — nên ghi
-- hoá đơn cho người mua thật bị RPC từ chối cả 4 lần (Digest
-- 996304164), còn nút 1-Click thì tự bịa số hoá đơn/ký hiệu/ngày/
-- người mua (HD-821958, 1C26TBB, 02/12/2026, Apeiron) rồi bị huỷ.
-- SỬA:
-- 1. Thêm cột buyer_partner_id (nullable, FK partners) vào
--    vat_invoices — ghi người mua thật, tách khỏi partner_id là
--    đối tác giữ kho. Hoá đơn cũ giữ NULL (không đổi số liệu).
-- 2. create_vat_invoice nhận thêm p_buyer_partner_id (mặc định
--    NULL, tương thích ngược cho lệnh gọi cũ) và lưu vào cột mới.
--    Bước kiểm tra "dòng thuộc chứng từ ĐÃ XÁC NHẬN và cùng một
--    đối tác giữ kho" GIỮ NGUYÊN, không nới lỏng. Vì đổi chữ ký
--    hàm nên DROP bản 6 tham số cũ rồi tạo bản 7 tham số mới, và
--    cấp lại quyền thực thi như 0020 (revoke public/anon, grant
--    authenticated).
-- 3. Guard header: người mua đã chốt thì không được đổi (như ngành
--    và tổng tiền đã chốt).
-- KHÔNG ĐỔI: cách tính trước-thuế/VAT/tổng tiền, chia giảm giá,
-- chặn trộn ngành, quyền ngành, logic phải thu/phải trả, và cách
-- chứng từ bán ghi partner_id (vẫn là đối tác giữ kho).
-- ---------------------------------------------------------------------
BEGIN;

-- ---------------------------------------------------------------------
-- 1. Cột người mua trên hoá đơn GTGT (đặt cuối bảng, không chèn giữa).
-- ---------------------------------------------------------------------
ALTER TABLE public.vat_invoices
  ADD COLUMN IF NOT EXISTS buyer_partner_id uuid REFERENCES public.partners(id);
CREATE INDEX IF NOT EXISTS idx_vat_invoices_buyer ON public.vat_invoices(buyer_partner_id);

-- ---------------------------------------------------------------------
-- 2. create_vat_invoice bản 7 tham số (bản sao 0029 + người mua).
--    DROP bản 6 tham số cũ trước để không còn hai overload song song.
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.create_vat_invoice(uuid, text, text, date, text, uuid[]);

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

  RETURN v_invoice;
END;
$$;
REVOKE ALL ON FUNCTION public.create_vat_invoice(uuid, text, text, date, text, uuid[], uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_vat_invoice(uuid, text, text, date, text, uuid[], uuid) TO authenticated;

-- ---------------------------------------------------------------------
-- 3. Guard header: người mua đã chốt thì không được đổi.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tvk_guard_vat_invoice_header()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF OLD.business_line_id IS NOT NULL
     AND NEW.business_line_id IS DISTINCT FROM OLD.business_line_id THEN
    RAISE EXCEPTION 'Ngành của hoá đơn GTGT đã chốt, không được đổi.';
  END IF;
  IF OLD.total_before_tax IS NOT NULL
     AND NEW.total_before_tax IS DISTINCT FROM OLD.total_before_tax THEN
    RAISE EXCEPTION 'Tổng trước thuế của hoá đơn GTGT đã chốt, không được sửa trực tiếp.';
  END IF;
  IF OLD.total_vat IS NOT NULL
     AND NEW.total_vat IS DISTINCT FROM OLD.total_vat THEN
    RAISE EXCEPTION 'Tổng thuế GTGT của hoá đơn GTGT đã chốt, không được sửa trực tiếp.';
  END IF;
  IF OLD.total_amount IS NOT NULL
     AND NEW.total_amount IS DISTINCT FROM OLD.total_amount THEN
    RAISE EXCEPTION 'Tổng tiền hoá đơn GTGT đã chốt, không được sửa trực tiếp.';
  END IF;
  IF OLD.buyer_partner_id IS NOT NULL
     AND NEW.buyer_partner_id IS DISTINCT FROM OLD.buyer_partner_id THEN
    RAISE EXCEPTION 'Người mua trên hoá đơn GTGT đã chốt, không được đổi.';
  END IF;
  RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------
-- 4. Kiểm chứng cuối migration.
-- ---------------------------------------------------------------------
DO $$
DECLARE
  v_args integer;
  v_old integer;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'vat_invoices'
       AND column_name = 'buyer_partner_id'
  ) THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: vat_invoices.buyer_partner_id chưa có.';
  END IF;
  SELECT count(*) INTO v_args FROM pg_proc
   WHERE proname = 'create_vat_invoice'
     AND pg_get_function_arguments(oid) LIKE '%p_buyer_partner_id%';
  IF v_args <> 1 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: create_vat_invoice bản có p_buyer_partner_id không đúng 1 bản, đang có %.', v_args;
  END IF;
  SELECT count(*) INTO v_old FROM pg_proc
   WHERE proname = 'create_vat_invoice' AND pronargs = 6;
  IF v_old > 0 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: còn % bản create_vat_invoice 6 tham số cũ.', v_old;
  END IF;
  RAISE NOTICE 'POST-CHECK | 0033 OK | buyer_partner_id co, create_vat_invoice 7 tham so, ban 6 tham so cu da xoa';
END $$;

COMMIT;

-- ---------------------------------------------------------------------
-- KIỂM TRA TRƯỚC KHI CHẠY LIVE (chỉ đọc, chạy trong SQL Editor):
-- 1) Cột buyer_partner_id chưa có (kỳ vọng: 0 dòng):
--    select column_name from information_schema.columns
--     where table_schema = 'public' and table_name = 'vat_invoices'
--       and column_name = 'buyer_partner_id';
-- 2) Chỉ có đúng 1 bản create_vat_invoice 6 tham số (bản 0029):
--    select pg_get_function_identity_arguments(oid) from pg_proc
--     where proname = 'create_vat_invoice';
-- SAU KHI CHẠY (kiểm chứng): cột có, hàm 7 tham số, không còn bản 6:
--    select pg_get_function_identity_arguments(oid) from pg_proc
--     where proname = 'create_vat_invoice';
-- ---------------------------------------------------------------------
