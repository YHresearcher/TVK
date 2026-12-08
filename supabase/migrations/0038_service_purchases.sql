-- 0038_service_purchases.sql
-- ---------------------------------------------------------------------
-- VẤN ĐỀ (phát hiện 08/12/2026 khi nhập 2 hoá đơn mua mới):
-- Cả 2 đều là mua DỊCH VỤ / hàng không nhập kho, không ghi được vào
-- hệ thống bằng luồng hiện có:
--   - HĐ 1984 (Âu Châu, 07/12/2026): 3 chuyến cước vận chuyển
--     2.200.000đ/chuyến = 6.600.000đ + VAT 8% 528.000đ = 7.128.000đ.
--   - HĐ 616 (Jaros Candle, 26/11/2026): 2 lẵng hoa nến 1.169.014đ
--     = 2.338.028đ − giảm 14.028đ (20% thuế GTGT theo NQ 204/2025/QH15,
--     hoá đơn bán hàng phương pháp trực tiếp, KHÔNG có VAT đầu vào)
--     = 2.324.000đ.
-- Cả 2 đều CHƯA TRẢ (còn nợ NCC). Phiếu nhập (PN) chỉ nhận hàng hoá
-- vào kho; form chi vận hành chỉ ghi tiền mặt đã chi ra (ghi khi chưa
-- trả sẽ làm sai số dư quỹ). Cần phiếu mua dịch vụ tạo công nợ mà
-- KHÔNG động tới kho.
--
-- THIẾT KẾ (đối xứng PN + 0036, nhưng không tạo lô / không ghi sổ kho):
-- 1. service_purchases + service_purchase_lines: NCC, số/ký hiệu/ngày
--    hoá đơn, khoản mục chi (cash_categories.code — CHI_VAN_CHUYEN
--    cho cước, CHI_TIEP_KHACH cho quà tặng), dòng dịch vụ tự do
--    (mô tả, số lượng, đơn giá), thuế suất GTGT mặc định 8, tổng
--    trước-thuế / VAT / tổng (ghi khi xác nhận, như PN).
--    - receipt_date = NGÀY HOÁ ĐƠN (không có ngày nhập kho riêng
--      cho dịch vụ); hạn trả = receipt_date + NCC.purchase_pay_days,
--      đúng quy tắc PN (0021).
--    - adjustment_amount (>= 0) + adjustment_note: khoản GIẢM TRỪ
--      ghi riêng, KHÔNG bóp đơn giá dòng. HĐ 616: dòng giữ nguyên
--      1.169.014đ, giảm 14.028đ ghi ở đây với ghi chú NQ 204.
--    - Mã phiếu: DV-YYMM-NNNN (assign_doc_code('DV')).
-- 2. supplier_payables: thêm service_purchase_id + source_kind
--    'SERVICE' vào chk_payable_source (khoản dịch vụ: chỉ có
--    service_purchase_id, không có 3 tham chiếu ký gửi, không có
--    purchase_receipt_id). Tách cột theo quy ước 0036:
--    amount = amount_before_tax + amount_vat, với
--    amount_before_tax = trước-thuế − giảm trừ, amount_vat = VAT.
--    HĐ 616: 2.338.028 − 14.028 = 2.324.000, VAT 0.
--    HĐ 1984: 6.600.000 + VAT 528.000 = 7.128.000.
-- 3. confirm_service_purchase: khoá phiếu, chỉ DRAFT, ≥ 1 dòng,
--    VAT 0–100, giảm trừ ≤ trước-thuế + VAT, tổng > 0; tạo 1 khoản
--    phải trả trong cùng giao dịch; chặn xác nhận 2 lần (status +
--    NOT EXISTS khoản phải trả). KHÔNG tạo lô, KHÔNG ghi sổ kho.
-- 4. delete_service_purchase: chỉ OWNER, chỉ phiếu DRAFT chưa có
--    công nợ — theo mẫu delete_draft_allocation (0035).
-- 5. BẮT BUỘC để trả tiền cho khoản dịch vụ được: mở rộng 2 hàm
--    dùng chung — tvk_fill_obligation_business_line (tự điền ngành
--    từ phiếu dịch vụ) và tvk_resolve_obligation_line (ngành khi
--    ghi/đảo thanh toán, 0027). Không mở rộng thì trả tiền cho khoản
--    SERVICE sẽ lỗi "Không xác định được ngành hàng".
-- 6. RLS theo mẫu purchase_receipts (0003): xem OWNER/WAREHOUSE/
--    ACCOUNTING, ghi OWNER/WAREHOUSE; dòng được xoá (nháp). GRANT
--    bảng đã có sẵn qua default privileges (0005); RPC cấp EXECUTE
--    cho authenticated (theo mẫu 0020/0027).
--
-- KHÔNG ĐỔI: luồng PN, lô/tồn kho, giá vốn, chứng từ bán, hoá đơn
-- GTGT, ghi thanh toán, form chi vận hành. Dashboard + trang phải
-- trả tự cộng khoản SERVICE vì v_debt_by_line (0030) và
-- v_supplier_consignment (0001) cộng MỌI khoản phải trả UNPAID/
-- PARTIAL, không phân biệt source_kind; qty NULL không làm lệch
-- cột "đã bán" của view đối soát (sum bỏ qua NULL, như khoản PN).
-- KHÔNG lập sổ VAT đầu vào (quyết 0036 giữ nguyên — chỉ lưu tách
-- cột như PN). KHÔNG backfill dữ liệu live: 2 hoá đơn trên nhập
-- bằng giao diện sau khi deploy.
-- ---------------------------------------------------------------------
BEGIN;

-- ---------------------------------------------------------------------
-- 1. Bảng phiếu mua dịch vụ + dòng.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.service_purchases (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  doc_code              text NOT NULL UNIQUE,
  supplier_id           uuid NOT NULL REFERENCES public.suppliers(id),
  receipt_date          date NOT NULL DEFAULT CURRENT_DATE,
  supplier_invoice_no   text,
  supplier_invoice_symbol text,
  expense_category_code text NOT NULL REFERENCES public.cash_categories(code),
  vat_rate              numeric(5,2) NOT NULL DEFAULT 8,
  adjustment_amount     numeric(15,2) NOT NULL DEFAULT 0 CHECK (adjustment_amount >= 0),
  adjustment_note       text,
  total_before_tax      numeric(15,2),
  total_vat             numeric(15,2),
  total_amount          numeric(15,2) NOT NULL DEFAULT 0,
  status                doc_status NOT NULL DEFAULT 'DRAFT',
  note                  text,
  business_line_id      uuid REFERENCES public.business_lines(id),
  created_by            uuid REFERENCES public.profiles(id),
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_service_purchases_supplier
  ON public.service_purchases (supplier_id, status);
CREATE INDEX IF NOT EXISTS idx_service_purchases_business_line
  ON public.service_purchases (business_line_id);
COMMENT ON TABLE public.service_purchases IS 'Phiếu mua dịch vụ / hàng không nhập kho (DV): tạo công nợ NCC, không tạo lô, không ghi sổ kho (migration 0038)';
COMMENT ON COLUMN public.service_purchases.receipt_date IS 'Ngày hoá đơn của NCC — mốc tính hạn trả (receipt_date + NCC.purchase_pay_days, như PN). Không có ngày nhập kho riêng cho dịch vụ (migration 0038)';
COMMENT ON COLUMN public.service_purchases.expense_category_code IS 'Khoản mục chi vận hành (cash_categories.code), vd CHI_VAN_CHUYEN, CHI_TIEP_KHACH (migration 0038)';
COMMENT ON COLUMN public.service_purchases.adjustment_amount IS 'Khoản giảm trừ ghi riêng, KHÔNG bóp đơn giá dòng — vd giảm 14.028đ thuế GTGT theo NQ 204/2025/QH15 trên HĐ bán hàng phương pháp trực tiếp (migration 0038)';
COMMENT ON COLUMN public.service_purchases.total_before_tax IS 'Tổng tiền dịch vụ chưa VAT = sum(qty * unit_price), ghi khi xác nhận (migration 0038)';
COMMENT ON COLUMN public.service_purchases.total_vat IS 'VAT đầu vào = ROUND(trước-thuế * vat_rate / 100, 2); = 0 với hoá đơn bán hàng phương pháp trực tiếp (migration 0038)';

DROP TRIGGER IF EXISTS trg_sp_code ON public.service_purchases;
CREATE TRIGGER trg_sp_code BEFORE INSERT ON public.service_purchases
  FOR EACH ROW EXECUTE FUNCTION assign_doc_code('DV');
DROP TRIGGER IF EXISTS trg_sp_updated ON public.service_purchases;
CREATE TRIGGER trg_sp_updated BEFORE UPDATE ON public.service_purchases
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

CREATE TABLE IF NOT EXISTS public.service_purchase_lines (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  purchase_id uuid NOT NULL REFERENCES public.service_purchases(id) ON DELETE CASCADE,
  description text NOT NULL,
  qty         numeric(15,2) NOT NULL CHECK (qty > 0),
  unit_price  numeric(15,2) NOT NULL CHECK (unit_price >= 0)
);
CREATE INDEX IF NOT EXISTS idx_sp_lines_purchase
  ON public.service_purchase_lines (purchase_id);
COMMENT ON TABLE public.service_purchase_lines IS 'Dòng dịch vụ tự do: mô tả + số lượng + đơn giá (chưa VAT). Thành tiền dòng = qty * unit_price (migration 0038)';

-- ---------------------------------------------------------------------
-- 2. RLS theo mẫu purchase_receipts (0003): xem OWNER/WAREHOUSE/
--    ACCOUNTING, ghi OWNER/WAREHOUSE; dòng nháp được xoá.
-- ---------------------------------------------------------------------
ALTER TABLE public.service_purchases ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.service_purchase_lines ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS pol_service_purchases_sel ON public.service_purchases;
CREATE POLICY pol_service_purchases_sel ON public.service_purchases FOR SELECT TO authenticated
  USING (current_app_role() = ANY (ARRAY['OWNER','WAREHOUSE','ACCOUNTING']::app_role[]));
DROP POLICY IF EXISTS pol_service_purchases_ins ON public.service_purchases;
CREATE POLICY pol_service_purchases_ins ON public.service_purchases FOR INSERT TO authenticated
  WITH CHECK (current_app_role() = ANY (ARRAY['OWNER','WAREHOUSE']::app_role[]));
DROP POLICY IF EXISTS pol_service_purchases_upd ON public.service_purchases;
CREATE POLICY pol_service_purchases_upd ON public.service_purchases FOR UPDATE TO authenticated
  USING (current_app_role() = ANY (ARRAY['OWNER','WAREHOUSE']::app_role[]))
  WITH CHECK (current_app_role() = ANY (ARRAY['OWNER','WAREHOUSE']::app_role[]));

DROP POLICY IF EXISTS pol_service_purchase_lines_sel ON public.service_purchase_lines;
CREATE POLICY pol_service_purchase_lines_sel ON public.service_purchase_lines FOR SELECT TO authenticated
  USING (current_app_role() = ANY (ARRAY['OWNER','WAREHOUSE','ACCOUNTING']::app_role[]));
DROP POLICY IF EXISTS pol_service_purchase_lines_ins ON public.service_purchase_lines;
CREATE POLICY pol_service_purchase_lines_ins ON public.service_purchase_lines FOR INSERT TO authenticated
  WITH CHECK (current_app_role() = ANY (ARRAY['OWNER','WAREHOUSE']::app_role[]));
DROP POLICY IF EXISTS pol_service_purchase_lines_upd ON public.service_purchase_lines;
CREATE POLICY pol_service_purchase_lines_upd ON public.service_purchase_lines FOR UPDATE TO authenticated
  USING (current_app_role() = ANY (ARRAY['OWNER','WAREHOUSE']::app_role[]))
  WITH CHECK (current_app_role() = ANY (ARRAY['OWNER','WAREHOUSE']::app_role[]));
DROP POLICY IF EXISTS pol_service_purchase_lines_del ON public.service_purchase_lines;
CREATE POLICY pol_service_purchase_lines_del ON public.service_purchase_lines FOR DELETE TO authenticated
  USING (current_app_role() = ANY (ARRAY['OWNER','WAREHOUSE']::app_role[]));

-- ---------------------------------------------------------------------
-- 3. supplier_payables: thêm nguồn SERVICE.
-- ---------------------------------------------------------------------
ALTER TABLE public.supplier_payables
  ADD COLUMN IF NOT EXISTS service_purchase_id uuid REFERENCES public.service_purchases(id);
COMMENT ON COLUMN public.supplier_payables.service_purchase_id IS 'Phiếu mua dịch vụ gốc, chỉ dùng khi source_kind = SERVICE (migration 0038)';
COMMENT ON COLUMN public.supplier_payables.source_kind IS 'CONSIGNMENT_SALE: bán lô ký gửi; PURCHASE: nhập mua hàng; SERVICE: mua dịch vụ không nhập kho (migration 0038)';

ALTER TABLE public.supplier_payables DROP CONSTRAINT IF EXISTS chk_payable_source;
ALTER TABLE public.supplier_payables
  ADD CONSTRAINT chk_payable_source CHECK (
    (source_kind = 'PURCHASE' AND purchase_receipt_id IS NOT NULL
      AND service_purchase_id IS NULL
      AND source_document_id IS NULL AND source_line_id IS NULL AND batch_id IS NULL)
    OR
    (source_kind = 'SERVICE' AND service_purchase_id IS NOT NULL
      AND purchase_receipt_id IS NULL
      AND source_document_id IS NULL AND source_line_id IS NULL AND batch_id IS NULL)
    OR
    (source_kind = 'CONSIGNMENT_SALE' AND purchase_receipt_id IS NULL
      AND service_purchase_id IS NULL
      AND source_document_id IS NOT NULL AND source_line_id IS NOT NULL AND batch_id IS NOT NULL)
  );

-- ---------------------------------------------------------------------
-- 4. confirm_service_purchase — xác nhận phiếu dịch vụ, tạo công nợ.
--    Đối xứng confirm_purchase_receipt (0036) nhưng KHÔNG tạo lô,
--    KHÔNG ghi sổ kho.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.confirm_service_purchase(p_purchase_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r record;
  v_before_tax numeric;
  v_vat numeric;
  v_adjustment numeric;
  v_total numeric;
  v_rate numeric;
  v_pay_days integer;
  v_line_count integer;
BEGIN
  IF current_app_role() IS NULL OR current_app_role() NOT IN ('OWNER','WAREHOUSE') THEN
    RAISE EXCEPTION 'Chỉ Chủ cửa hàng và Thủ kho mới được xác nhận phiếu mua dịch vụ.';
  END IF;
  SELECT * INTO r FROM service_purchases WHERE id = p_purchase_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy phiếu mua dịch vụ %', p_purchase_id; END IF;
  IF r.status <> 'DRAFT' THEN RAISE EXCEPTION 'Phiếu % không ở trạng thái nháp', r.doc_code; END IF;

  SELECT count(*) INTO v_line_count FROM service_purchase_lines WHERE purchase_id = p_purchase_id;
  IF v_line_count = 0 THEN
    RAISE EXCEPTION 'Phiếu % chưa có dòng dịch vụ nào.', r.doc_code;
  END IF;

  -- Trước-thuế = tổng tiền dịch vụ chưa VAT; VAT tính trên trước-thuế.
  SELECT coalesce(sum(qty * unit_price), 0) INTO v_before_tax
    FROM service_purchase_lines WHERE purchase_id = p_purchase_id;
  v_rate := coalesce(r.vat_rate, 0);
  IF v_rate < 0 OR v_rate > 100 THEN
    RAISE EXCEPTION 'Thuế suất GTGT của phiếu % không hợp lệ: % phần trăm.', r.doc_code, v_rate;
  END IF;
  v_vat := round(v_before_tax * v_rate / 100, 2);
  v_adjustment := coalesce(r.adjustment_amount, 0);
  IF v_adjustment < 0 THEN
    RAISE EXCEPTION 'Khoản giảm trừ của phiếu % không được âm.', r.doc_code;
  END IF;
  IF v_adjustment > v_before_tax + v_vat THEN
    RAISE EXCEPTION 'Khoản giảm trừ % của phiếu % vượt tổng tiền trước giảm %.', v_adjustment, r.doc_code, v_before_tax + v_vat;
  END IF;
  v_total := v_before_tax + v_vat - v_adjustment;
  IF v_total <= 0 THEN
    RAISE EXCEPTION 'Tổng phải trả của phiếu % phải lớn hơn 0.', r.doc_code;
  END IF;

  UPDATE service_purchases
     SET status = 'CONFIRMED',
         total_amount = v_total,
         total_before_tax = v_before_tax,
         total_vat = v_vat
   WHERE id = p_purchase_id;

  -- Khoản phải trả dịch vụ: 1 khoản cho cả phiếu, bằng tổng tiền ĐÃ
  -- GỒM VAT và ĐÃ TRỪ giảm trừ; tách cột giữ bất biến
  -- amount = amount_before_tax + amount_vat (quy ước 0036):
  -- amount_before_tax = trước-thuế − giảm trừ, amount_vat = VAT.
  -- Hạn trả = ngày hoá đơn + số ngày trả khi mua hàng của NCC đó.
  -- Chỉ tạo khi chưa có khoản nào cho phiếu này (chặn xác nhận 2 lần).
  IF NOT EXISTS (SELECT 1 FROM supplier_payables WHERE service_purchase_id = p_purchase_id) THEN
    SELECT purchase_pay_days INTO v_pay_days FROM suppliers WHERE id = r.supplier_id;
    INSERT INTO supplier_payables (supplier_id, source_kind, service_purchase_id,
                                   amount, amount_before_tax, amount_vat,
                                   business_line_id, due_date)
    VALUES (r.supplier_id, 'SERVICE', p_purchase_id,
            v_total, v_before_tax - v_adjustment, v_vat,
            r.business_line_id,
            r.receipt_date + coalesce(v_pay_days, 30));
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.confirm_service_purchase(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.confirm_service_purchase(uuid) TO authenticated;

-- ---------------------------------------------------------------------
-- 5. delete_service_purchase — xoá phiếu dịch vụ NHÁP (chỉ OWNER),
--    theo mẫu delete_draft_allocation (0035).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.delete_service_purchase(p_purchase_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r record;
  v_rows integer;
BEGIN
  IF current_app_role() IS NULL OR current_app_role() <> 'OWNER' THEN
    RAISE EXCEPTION 'Chỉ Chủ cửa hàng mới được xoá phiếu mua dịch vụ.';
  END IF;
  SELECT * INTO r FROM service_purchases WHERE id = p_purchase_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Không tìm thấy phiếu mua dịch vụ %', p_purchase_id; END IF;
  IF r.status <> 'DRAFT' THEN RAISE EXCEPTION 'Phiếu % không ở trạng thái nháp — không được xoá.', r.doc_code; END IF;
  IF EXISTS (SELECT 1 FROM supplier_payables WHERE service_purchase_id = p_purchase_id) THEN
    RAISE EXCEPTION 'Phiếu % đã có khoản phải trả — không được xoá.', r.doc_code;
  END IF;
  DELETE FROM service_purchase_lines WHERE purchase_id = p_purchase_id;
  DELETE FROM service_purchases WHERE id = p_purchase_id;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 1 THEN
    RAISE EXCEPTION 'Xoá phiếu mua dịch vụ thất bại (đã xoá % phiếu, kỳ vọng 1).', v_rows;
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.delete_service_purchase(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.delete_service_purchase(uuid) TO authenticated;

-- ---------------------------------------------------------------------
-- 6. Mở rộng 2 hàm dùng chung cho nguồn SERVICE (bắt buộc để trả
--    tiền cho khoản dịch vụ được — xem đầu file).
--    a. tvk_fill_obligation_business_line (0029): tự điền ngành từ
--       phiếu dịch vụ khi tạo khoản phải trả.
--    b. tvk_resolve_obligation_line (0027): ngành khi ghi/đảo
--       thanh toán cho khoản phải trả dịch vụ.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tvk_fill_obligation_business_line()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_line uuid;
BEGIN
  IF NEW.business_line_id IS NOT NULL THEN
    RETURN NEW;
  END IF;
  IF TG_TABLE_NAME = 'partner_receivables' THEN
    IF NEW.source_document_id IS NOT NULL THEN
      SELECT business_line_id INTO v_line
        FROM public.sales_documents WHERE id = NEW.source_document_id;
      NEW.business_line_id := v_line;
    END IF;
  ELSIF TG_TABLE_NAME = 'supplier_payables' THEN
    IF NEW.source_kind = 'PURCHASE' AND NEW.purchase_receipt_id IS NOT NULL THEN
      SELECT business_line_id INTO v_line
        FROM public.purchase_receipts WHERE id = NEW.purchase_receipt_id;
      NEW.business_line_id := v_line;
    ELSIF NEW.source_kind = 'SERVICE' AND NEW.service_purchase_id IS NOT NULL THEN
      SELECT business_line_id INTO v_line
        FROM public.service_purchases WHERE id = NEW.service_purchase_id;
      NEW.business_line_id := v_line;
    ELSIF NEW.source_kind = 'CONSIGNMENT_SALE' AND NEW.source_document_id IS NOT NULL THEN
      SELECT business_line_id INTO v_line
        FROM public.sales_documents WHERE id = NEW.source_document_id;
      NEW.business_line_id := v_line;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.tvk_resolve_obligation_line(
  p_payable_id uuid,
  p_receivable_id uuid
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_doc_id uuid;
  v_receipt_id uuid;
  v_service_id uuid;
  v_kind text;
  v_line uuid;
  v_cnt integer;
BEGIN
  IF (p_payable_id IS NULL) = (p_receivable_id IS NULL) THEN
    RAISE EXCEPTION 'tvk_resolve_obligation_line: phải cho đúng một trong payable_id / receivable_id.';
  END IF;

  IF p_receivable_id IS NOT NULL THEN
    SELECT source_document_id INTO v_doc_id
      FROM public.partner_receivables WHERE id = p_receivable_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Không tìm thấy khoản phải thu %', p_receivable_id;
    END IF;
    v_kind := 'SALES';
  ELSE
    SELECT source_kind, source_document_id, purchase_receipt_id, service_purchase_id
      INTO v_kind, v_doc_id, v_receipt_id, v_service_id
      FROM public.supplier_payables WHERE id = p_payable_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Không tìm thấy khoản phải trả %', p_payable_id;
    END IF;
  END IF;

  IF v_kind = 'PURCHASE' THEN
    SELECT business_line_id INTO v_line
      FROM public.purchase_receipts WHERE id = v_receipt_id;
    IF v_line IS NULL THEN
      SELECT count(DISTINCT p.business_line_id) INTO v_cnt
        FROM public.purchase_receipt_items i
        JOIN public.products p ON p.id = i.product_id
       WHERE i.receipt_id = v_receipt_id AND p.business_line_id IS NOT NULL;
      IF v_cnt = 1 THEN
        SELECT DISTINCT p.business_line_id INTO v_line
          FROM public.purchase_receipt_items i
          JOIN public.products p ON p.id = i.product_id
         WHERE i.receipt_id = v_receipt_id AND p.business_line_id IS NOT NULL;
      END IF;
    END IF;
  ELSIF v_kind = 'SERVICE' THEN
    -- Phiếu mua dịch vụ luôn có ngành (ghi lúc tạo phiếu); không có
    -- dòng hàng để suy ra ngành nên ngành NULL ở đây là lỗi dữ liệu.
    SELECT business_line_id INTO v_line
      FROM public.service_purchases WHERE id = v_service_id;
  ELSE
    SELECT business_line_id INTO v_line
      FROM public.sales_documents WHERE id = v_doc_id;
    IF v_line IS NULL THEN
      SELECT count(DISTINCT p.business_line_id) INTO v_cnt
        FROM public.sales_document_lines l
        JOIN public.products p ON p.id = l.product_id
       WHERE l.document_id = v_doc_id AND p.business_line_id IS NOT NULL;
      IF v_cnt = 1 THEN
        SELECT DISTINCT p.business_line_id INTO v_line
          FROM public.sales_document_lines l
          JOIN public.products p ON p.id = l.product_id
         WHERE l.document_id = v_doc_id AND p.business_line_id IS NOT NULL;
      END IF;
    END IF;
  END IF;

  IF v_line IS NULL THEN
    RAISE EXCEPTION 'Không xác định được ngành hàng cho khoản công nợ % — phân loại chứng từ gốc trước khi ghi nhận thanh toán.',
      coalesce(p_payable_id, p_receivable_id);
  END IF;
  RETURN v_line;
END $$;
REVOKE ALL ON FUNCTION public.tvk_resolve_obligation_line(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.tvk_resolve_obligation_line(uuid, uuid) TO authenticated;

-- ---------------------------------------------------------------------
-- Kiểm chứng cuối migration.
-- ---------------------------------------------------------------------
DO $$
DECLARE
  v_tables integer;
  v_cols integer;
  v_fn integer;
  v_bad integer;
BEGIN
  SELECT count(*) INTO v_tables
    FROM information_schema.tables
   WHERE table_schema = 'public'
     AND table_name IN ('service_purchases','service_purchase_lines');
  IF v_tables <> 2 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: thieu bang mua dich vu 0038, dang co %/2.', v_tables;
  END IF;

  SELECT count(*) INTO v_cols
    FROM information_schema.columns
   WHERE table_schema = 'public'
     AND ((table_name = 'service_purchases'
           AND column_name IN ('doc_code','supplier_id','receipt_date','supplier_invoice_no','supplier_invoice_symbol','expense_category_code','vat_rate','adjustment_amount','adjustment_note','total_before_tax','total_vat','total_amount','status','business_line_id'))
       OR (table_name = 'service_purchase_lines'
           AND column_name IN ('purchase_id','description','qty','unit_price'))
       OR (table_name = 'supplier_payables'
           AND column_name = 'service_purchase_id'));
  IF v_cols <> 19 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: thieu cot mua dich vu 0038, dang co %/19.', v_cols;
  END IF;

  SELECT count(*) INTO v_fn FROM pg_proc
   WHERE proname IN ('confirm_service_purchase','delete_service_purchase') AND pronargs = 1;
  IF v_fn <> 2 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: thieu RPC mua dich vu 0038, dang co %/2.', v_fn;
  END IF;

  -- Không còn khoản phải trả nào có VAT mà tổng lệch tách cột
  -- (bất biến 0036, áp cho cả nguồn SERVICE mới).
  SELECT count(*) INTO v_bad FROM public.supplier_payables
   WHERE amount_vat IS NOT NULL
     AND amount <> coalesce(amount_before_tax, 0) + coalesce(amount_vat, 0);
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: % khoan phai tra lech tong VAT.', v_bad;
  END IF;

  -- Không còn khoản SERVICE nào thiếu liên kết phiếu gốc.
  SELECT count(*) INTO v_bad FROM public.supplier_payables
   WHERE source_kind = 'SERVICE' AND service_purchase_id IS NULL;
  IF v_bad > 0 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: % khoan SERVICE thieu phieu goc.', v_bad;
  END IF;

  RAISE NOTICE 'POST-CHECK | 0038 OK | 2 bang DV moi, 19 cot, 2 RPC, chk_payable_source co SERVICE, resolve/fill line mo rong';
END $$;

COMMIT;

-- ---------------------------------------------------------------------
-- KIỂM TRA TRƯỚC KHI CHẠY LIVE (chỉ đọc): không có gì phải kiểm tra
-- trước — migration chỉ thêm bảng/cột/RPC mới, không sửa dữ liệu live.
-- SAU KHI CHẠY: nhập HĐ 1984 + HĐ 616 bằng giao diện (tab Mua dịch
-- vụ ở trang Nhập kho): tổng phải trả tăng 7.128.000 + 2.324.000 =
-- 9.452.000đ (từ 789.334.652đ lên 798.786.652đ); tồn kho không đổi.
-- ---------------------------------------------------------------------
