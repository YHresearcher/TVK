BEGIN;

-- D. Tổng tiền nháp chưa được chốt, nên kiểm tra trần ở RPC và khi chốt.
ALTER TABLE public.sales_documents ADD CONSTRAINT chk_sales_discount_goods
  CHECK (discount_amount >= 0 AND (status <> 'CONFIRMED' OR discount_amount <= subtotal))
  NOT VALID;

CREATE OR REPLACE FUNCTION public.confirm_sales_document(p_doc_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r sales_documents%ROWTYPE;
  line sales_document_lines%ROWTYPE;
  v_batch record;
  v_location locations%ROWTYPE;
  v_subtotal numeric;
  v_pay_days integer;
BEGIN
  IF current_app_role() IS NULL OR current_app_role() NOT IN ('OWNER', 'SALES') THEN
    RAISE EXCEPTION 'Chỉ Chủ cửa hàng và Bán hàng mới được xác nhận chứng từ bán hàng.';
  END IF;
  SELECT * INTO r FROM sales_documents WHERE id = p_doc_id FOR UPDATE;
  IF NOT FOUND OR r.status <> 'DRAFT' THEN
    RAISE EXCEPTION 'Chỉ xác nhận được chứng từ bán đang ở trạng thái nháp.';
  END IF;
  IF NOT user_can_access_business_line(auth.uid(), r.business_line_id) THEN
    RAISE EXCEPTION 'Tài khoản không có quyền trên ngành của chứng từ này.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM sales_document_lines WHERE document_id = r.id) THEN
    RAISE EXCEPTION 'Chứng từ bán cần ít nhất một dòng hàng.';
  END IF;
  SELECT sum(line_total) INTO v_subtotal FROM sales_document_lines WHERE document_id = r.id;
  IF r.discount_amount < 0 OR r.discount_amount > v_subtotal THEN
    RAISE EXCEPTION 'Giảm giá phải từ 0 đến tổng tiền hàng.';
  END IF;
  IF r.is_credit AND r.partner_id IS NULL THEN
    RAISE EXCEPTION 'Cần chọn đối tác khi bán chịu.';
  END IF;

  FOR line IN SELECT * FROM sales_document_lines WHERE document_id = r.id
               ORDER BY batch_id, from_location_id, id LOOP
    IF line.batch_id IS NULL THEN
      RAISE EXCEPTION 'Dòng bán thiếu lô hàng.';
    END IF;
    SELECT b.*, bl.code AS line_code INTO v_batch
      FROM stock_batches b JOIN products p ON p.id = b.product_id
      LEFT JOIN business_lines bl ON bl.id = p.business_line_id
      WHERE b.id = line.batch_id;
    IF NOT FOUND OR v_batch.product_id <> line.product_id THEN
      RAISE EXCEPTION 'Sản phẩm trên dòng bán không khớp với lô hàng.';
    END IF;
    IF (r.doc_kind = 'KG') <> (v_batch.ownership = 'CONSIGNED') THEN
      RAISE EXCEPTION 'Loại chứng từ không khớp với sở hữu của lô %.', v_batch.batch_code;
    END IF;
    IF v_batch.line_code = 'OIL' AND v_batch.expiry_date < r.doc_date THEN
      RAISE EXCEPTION 'Lô dầu % đã hết hạn vào ngày bán.', v_batch.batch_code;
    END IF;

    SELECT * INTO v_location FROM locations WHERE id = line.from_location_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Dòng bán thiếu kho xuất.';
    END IF;
    IF v_location.location_kind = 'PARTNER_VIRTUAL'
       AND v_location.partner_id IS DISTINCT FROM r.partner_id THEN
      RAISE EXCEPTION 'Kho xuất thuộc đối tác khác với chứng từ bán.';
    END IF;
    IF r.allocation_id IS NOT NULL OR line.allocation_line_id IS NOT NULL THEN
      IF v_location.location_kind <> 'PARTNER_VIRTUAL' OR NOT EXISTS (
        SELECT 1 FROM allocation_lines al
        JOIN allocation_slips a ON a.id = al.allocation_id
        WHERE al.id = line.allocation_line_id AND a.id = r.allocation_id
          AND a.status = 'CONFIRMED' AND a.partner_id = r.partner_id
          AND al.batch_id = line.batch_id AND al.product_id = line.product_id AND al.qty >= line.qty
          AND ((r.doc_kind = 'BH' AND al.nature = 'PURCHASED')
               OR (r.doc_kind = 'KG' AND al.nature = 'CONSIGNED'))
      ) THEN
        RAISE EXCEPTION 'Dòng phân bổ phải được xác nhận, đúng đối tác, lô hàng, loại hàng và đủ số lượng.';
      END IF;
    END IF;

    IF v_batch.ownership = 'CONSIGNED' AND line.unit_price < v_batch.unit_cost THEN
      RAISE EXCEPTION 'Giá bán thấp hơn giá vốn ký gửi của lô %.', v_batch.batch_code;
    END IF;
    INSERT INTO stock_movements (batch_id, movement_kind, qty, from_location_id,
                                 ref_doc_type, ref_doc_id, created_by)
    VALUES (line.batch_id, 'OUT_SALE', line.qty, line.from_location_id,
            'SALES_DOCUMENT', r.id, r.created_by);
    IF v_batch.ownership = 'CONSIGNED' THEN
      SELECT consignment_pay_days INTO v_pay_days FROM suppliers WHERE id = v_batch.supplier_id;
      INSERT INTO supplier_payables (supplier_id, source_document_id, source_line_id, batch_id,
                                     qty, unit_price, amount, due_date)
      VALUES (v_batch.supplier_id, r.id, line.id, line.batch_id,
              line.qty, v_batch.unit_cost, line.qty * v_batch.unit_cost,
              r.doc_date + coalesce(v_pay_days, 30));
    END IF;
  END LOOP;

  IF r.is_credit THEN
    SELECT payment_days INTO v_pay_days FROM partners WHERE id = r.partner_id;
    INSERT INTO partner_receivables (partner_id, source_document_id, amount, due_date)
    VALUES (r.partner_id, r.id, v_subtotal - r.discount_amount,
            r.doc_date + coalesce(v_pay_days, 0));
  END IF;
  UPDATE sales_documents SET subtotal = v_subtotal, total_amount = v_subtotal - discount_amount,
                             status = 'CONFIRMED'
   WHERE id = r.id;
END $$;

-- E. Người dùng chỉ sửa hạn và ghi chú. Các RPC hiện có vẫn dùng quyền
-- sở hữu hàm để ghi thanh toán hoặc chuyển người mua trên hóa đơn.
ALTER TABLE public.partner_receivables ADD COLUMN note text,
  ADD COLUMN terms_changed_at timestamptz, ADD COLUMN previous_due_date date;
ALTER TABLE public.supplier_payables ADD COLUMN note text,
  ADD COLUMN terms_changed_at timestamptz, ADD COLUMN previous_due_date date;
REVOKE UPDATE ON public.partner_receivables, public.supplier_payables FROM PUBLIC, anon, authenticated;
GRANT UPDATE (due_date, note) ON public.partner_receivables, public.supplier_payables TO authenticated;

CREATE FUNCTION public.tvk_track_debt_terms() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  NEW.terms_changed_at := now();
  IF NEW.due_date IS DISTINCT FROM OLD.due_date THEN
    NEW.previous_due_date := OLD.due_date;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER trg_track_receivable_terms BEFORE UPDATE OF due_date, note ON public.partner_receivables
  FOR EACH ROW WHEN (OLD.due_date IS DISTINCT FROM NEW.due_date OR OLD.note IS DISTINCT FROM NEW.note)
  EXECUTE FUNCTION public.tvk_track_debt_terms();
CREATE TRIGGER trg_track_payable_terms BEFORE UPDATE OF due_date, note ON public.supplier_payables
  FOR EACH ROW WHEN (OLD.due_date IS DISTINCT FROM NEW.due_date OR OLD.note IS DISTINCT FROM NEW.note)
  EXECUTE FUNCTION public.tvk_track_debt_terms();
REVOKE EXECUTE ON FUNCTION public.tvk_track_debt_terms() FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.tvk_guard_sensitive_master_data() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF TG_TABLE_NAME = 'locations' THEN
    IF TG_OP = 'UPDATE' AND NEW.partner_id IS DISTINCT FROM OLD.partner_id THEN
      RAISE EXCEPTION 'Không thể đổi đối tác của kho đã tạo.';
    END IF;
    RETURN NEW;
  END IF;

  IF current_user NOT IN ('authenticated', 'anon') OR current_app_role() = 'OWNER' THEN
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'partners' THEN
    IF TG_OP = 'INSERT' THEN
      IF NEW.tax_code IS NOT NULL OR NEW.payment_days <> 0 OR NEW.credit_limit <> 0 OR NEW.consignment_limit <> 0 THEN
        RAISE EXCEPTION 'Chỉ Chủ cửa hàng được đặt mã số thuế, hạn thanh toán và hạn mức của đối tác.';
      END IF;
    ELSIF NEW.tax_code IS DISTINCT FROM OLD.tax_code OR NEW.payment_days IS DISTINCT FROM OLD.payment_days
       OR NEW.credit_limit IS DISTINCT FROM OLD.credit_limit OR NEW.consignment_limit IS DISTINCT FROM OLD.consignment_limit THEN
      RAISE EXCEPTION 'Chỉ Chủ cửa hàng được sửa mã số thuế, hạn thanh toán và hạn mức của đối tác.';
    END IF;
  ELSIF TG_TABLE_NAME = 'suppliers' THEN
    IF (TG_OP = 'INSERT' AND NEW.allow_sub_consignment)
       OR (TG_OP = 'UPDATE' AND NEW.allow_sub_consignment IS DISTINCT FROM OLD.allow_sub_consignment) THEN
      RAISE EXCEPTION 'Chỉ Chủ cửa hàng được đổi quyền gửi tiếp hàng ký gửi.';
    END IF;
  ELSIF TG_TABLE_NAME = 'products' THEN
    IF (TG_OP = 'INSERT' AND (NEW.retail_price <> 0 OR NEW.garage_price <> 0 OR NEW.wholesale_price <> 0))
       OR (TG_OP = 'UPDATE' AND (NEW.retail_price IS DISTINCT FROM OLD.retail_price
           OR NEW.garage_price IS DISTINCT FROM OLD.garage_price
           OR NEW.wholesale_price IS DISTINCT FROM OLD.wholesale_price)) THEN
      RAISE EXCEPTION 'Chỉ Chủ cửa hàng được đặt hoặc sửa giá bán sản phẩm.';
    END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER trg_guard_partner_terms BEFORE INSERT OR UPDATE ON public.partners
  FOR EACH ROW EXECUTE FUNCTION public.tvk_guard_sensitive_master_data();
CREATE TRIGGER trg_guard_supplier_terms BEFORE INSERT OR UPDATE ON public.suppliers
  FOR EACH ROW EXECUTE FUNCTION public.tvk_guard_sensitive_master_data();
CREATE TRIGGER trg_guard_product_prices BEFORE INSERT OR UPDATE ON public.products
  FOR EACH ROW EXECUTE FUNCTION public.tvk_guard_sensitive_master_data();
CREATE TRIGGER trg_guard_location_partner BEFORE UPDATE ON public.locations
  FOR EACH ROW EXECUTE FUNCTION public.tvk_guard_sensitive_master_data();
REVOKE EXECUTE ON FUNCTION public.tvk_guard_sensitive_master_data() FROM PUBLIC, anon, authenticated;

ALTER POLICY pol_products_del ON public.products USING (current_app_role() = 'OWNER');
ALTER POLICY pol_locations_del ON public.locations
  USING (current_app_role() = 'OWNER' OR (current_app_role() = 'WAREHOUSE' AND location_kind = 'OWN_WAREHOUSE'));
ALTER POLICY pol_locations_ins ON public.locations
  WITH CHECK (current_app_role() = 'OWNER' OR (current_app_role() = 'WAREHOUSE' AND location_kind = 'OWN_WAREHOUSE'));

-- F. Phiếu khách trả ghi rõ dòng bán. Phiếu trả NCC lấy phiếu nhập gốc từ lô.
ALTER TABLE public.return_items
  ADD COLUMN sales_document_line_id uuid REFERENCES public.sales_document_lines(id);
CREATE INDEX idx_return_items_sale_line ON public.return_items (sales_document_line_id)
  WHERE sales_document_line_id IS NOT NULL;

-- Thủ kho cần chọn cả lô đã bán hết. Chỉ hiện mã và số lượng, theo quyền ngành.
CREATE VIEW public.v_return_sale_lines WITH (security_barrier = true) AS
SELECT l.id AS sales_line_id, d.doc_code, d.doc_date, d.partner_id, d.business_line_id,
       l.batch_id, b.batch_code, p.sku, p.name AS product_name, l.qty AS sold_qty
FROM public.sales_document_lines l
JOIN public.sales_documents d ON d.id = l.document_id
JOIN public.stock_batches b ON b.id = l.batch_id
JOIN public.products p ON p.id = l.product_id
WHERE d.status = 'CONFIRMED'
  AND (SELECT public.current_app_role()) IN ('OWNER', 'WAREHOUSE')
  AND public.user_can_access_business_line((SELECT auth.uid()), d.business_line_id);
REVOKE ALL ON public.v_return_sale_lines FROM PUBLIC, anon;
GRANT SELECT ON public.v_return_sale_lines TO authenticated;

-- Thao tác công nợ nội bộ. Khóa cùng hàng mà thanh toán khóa trong 0048.
CREATE FUNCTION public.tvk_credit_return_payable(p_id uuid, p_value numeric) RETURNS void
LANGUAGE plpgsql SET search_path = public AS $$
DECLARE
  v_debt supplier_payables%ROWTYPE;
  v_credit numeric;
  v_tax numeric;
BEGIN
  SELECT * INTO v_debt FROM supplier_payables WHERE id = p_id FOR NO KEY UPDATE;
  IF NOT FOUND OR v_debt.status = 'CANCELLED' OR p_value <= 0 THEN RETURN; END IF;
  IF v_debt.amount_paid > 0 THEN
    RAISE EXCEPTION 'Khoản phải trả đã có thanh toán. Nhờ Kế toán xử lý hoàn tiền và đảo phiếu chi trước khi xác nhận trả hàng.';
  END IF;
  v_credit := least(p_value, v_debt.amount - v_debt.amount_paid);
  IF v_credit <= 0 THEN RETURN; END IF;
  v_tax := round(v_credit * v_debt.amount_vat / v_debt.amount, 2);
  UPDATE supplier_payables
     SET amount = amount - v_credit,
         amount_vat = amount_vat - v_tax,
         amount_before_tax = amount_before_tax - (v_credit - coalesce(v_tax, 0)),
         status = CASE WHEN amount - v_credit = amount_paid THEN 'PAID'::balance_status
                       ELSE 'UNPAID'::balance_status END
   WHERE id = p_id;
END $$;
REVOKE EXECUTE ON FUNCTION public.tvk_credit_return_payable(uuid, numeric) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.confirm_return_document(p_return_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r return_documents%ROWTYPE;
  item return_items%ROWTYPE;
  v_batch stock_batches%ROWTYPE;
  v_sale record;
  v_from locations%ROWTYPE;
  v_to locations%ROWTYPE;
  v_kind movement_type;
  v_debt partner_receivables%ROWTYPE;
  v_payable_id uuid;
  v_installment record;
  v_previously_returned numeric;
  v_in_this_return numeric;
  v_original_qty numeric;
  v_doc_subtotal numeric;
  v_net numeric;
  v_credit numeric;
  v_prior_value numeric;
BEGIN
  IF current_app_role() IS NULL OR current_app_role() NOT IN ('OWNER', 'WAREHOUSE') THEN
    RAISE EXCEPTION 'Chỉ Chủ cửa hàng và Thủ kho mới được xác nhận phiếu trả hàng.';
  END IF;
  SELECT * INTO r FROM return_documents WHERE id = p_return_id FOR UPDATE;
  IF NOT FOUND OR r.status <> 'DRAFT' THEN
    RAISE EXCEPTION 'Chỉ xác nhận được phiếu trả hàng đang ở trạng thái nháp.';
  END IF;
  IF NOT user_can_access_business_line(auth.uid(), r.business_line_id) THEN
    RAISE EXCEPTION 'Tài khoản không có quyền trên ngành của phiếu trả hàng.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM return_items WHERE return_id = r.id) THEN
    RAISE EXCEPTION 'Phiếu trả hàng cần ít nhất một dòng hàng.';
  END IF;

  IF r.return_kind = 'CUSTOMER_RETURN' THEN
    -- Cùng thứ tự khóa với lập hóa đơn GTGT. Khóa chứng từ trước khi
    -- tính tổng tiền đã trả lại ở những dòng khác của cùng chứng từ.
    PERFORM 1 FROM sales_document_lines l
      WHERE l.id IN (SELECT sales_document_line_id FROM return_items WHERE return_id = r.id)
      ORDER BY l.id FOR UPDATE;
    PERFORM 1 FROM sales_documents d WHERE d.id IN (
      SELECT l.document_id FROM sales_document_lines l
      JOIN return_items i ON i.sales_document_line_id = l.id WHERE i.return_id = r.id
    ) ORDER BY d.id FOR UPDATE;
  END IF;
  -- Các phiếu trả cùng lô đọc số đã trả theo thứ tự. Dùng khóa riêng
  -- để trigger sổ kho vẫn lấy khóa vị trí rồi mới cập nhật lô.
  PERFORM pg_advisory_xact_lock(hashtextextended(lots.batch_id::text, 49))
  FROM (
    SELECT DISTINCT batch_id FROM return_items WHERE return_id = r.id ORDER BY batch_id
  ) lots;

  -- Cùng thứ tự khóa với phiếu thu/chi và phiếu đảo trong 0048.
  IF r.return_kind = 'CUSTOMER_RETURN' THEN
    PERFORM 1 FROM supplier_payables
     WHERE source_line_id IN (SELECT sales_document_line_id FROM return_items WHERE return_id = r.id)
     ORDER BY id FOR NO KEY UPDATE;
    PERFORM 1 FROM partner_receivables WHERE source_document_id IN (
      SELECT l.document_id FROM sales_document_lines l
      JOIN return_items i ON i.sales_document_line_id = l.id WHERE i.return_id = r.id
    ) ORDER BY id FOR NO KEY UPDATE;
  ELSIF r.return_kind = 'SUPPLIER_RETURN' THEN
    PERFORM 1 FROM supplier_payables WHERE purchase_receipt_id IN (
      SELECT b.source_doc_id FROM stock_batches b JOIN return_items i ON i.batch_id = b.id
      WHERE i.return_id = r.id AND b.source_doc_type = 'PURCHASE_RECEIPT'
    ) ORDER BY id FOR NO KEY UPDATE;
  END IF;

  FOR item IN SELECT * FROM return_items WHERE return_id = r.id ORDER BY batch_id, id LOOP
    SELECT * INTO v_batch FROM stock_batches WHERE id = item.batch_id;
    SELECT * INTO v_from FROM locations WHERE id = item.from_location_id;
    SELECT * INTO v_to FROM locations WHERE id = item.to_location_id;
    IF r.return_kind <> 'CUSTOMER_RETURN' AND item.sales_document_line_id IS NOT NULL THEN
      RAISE EXCEPTION 'Chỉ chọn dòng bán gốc khi khách trả hàng.';
    END IF;

    CASE r.return_kind
    WHEN 'CUSTOMER_RETURN' THEN
      IF item.from_location_id IS NOT NULL OR v_to.location_kind IS DISTINCT FROM 'OWN_WAREHOUSE' THEN
        RAISE EXCEPTION 'Hàng khách trả phải nhập vào kho TVK.';
      END IF;
      SELECT l.document_id, l.batch_id, l.qty, l.unit_price, d.partner_id, d.is_credit,
             d.discount_amount, d.status, d.doc_date, d.business_line_id
        INTO v_sale FROM sales_document_lines l JOIN sales_documents d ON d.id = l.document_id
       WHERE l.id = item.sales_document_line_id;
      IF NOT FOUND OR v_sale.status <> 'CONFIRMED' OR v_sale.batch_id IS DISTINCT FROM item.batch_id
         OR v_sale.business_line_id IS DISTINCT FROM r.business_line_id OR r.return_date < v_sale.doc_date THEN
        RAISE EXCEPTION 'Cần chọn dòng trên chứng từ bán gốc đã xác nhận, đúng lô, ngành và ngày bán.';
      END IF;
      SELECT * INTO v_debt FROM partner_receivables WHERE source_document_id = v_sale.document_id FOR NO KEY UPDATE;
      IF r.partner_id IS DISTINCT FROM v_sale.partner_id
         AND (v_debt.id IS NULL OR r.partner_id IS DISTINCT FROM v_debt.partner_id) THEN
        RAISE EXCEPTION 'Đối tác trả hàng không khớp với chứng từ bán gốc.';
      END IF;
      IF EXISTS (
        SELECT 1 FROM vat_invoice_lines vl JOIN vat_invoices vi ON vi.id = vl.vat_invoice_id
        WHERE vl.sales_document_line_id = item.sales_document_line_id AND vl.is_active AND vi.status = 'ISSUED'
      ) THEN
        RAISE EXCEPTION 'Dòng hàng đã có hóa đơn GTGT. Hãy hủy hóa đơn trước khi xác nhận trả hàng.';
      END IF;

      SELECT coalesce(sum(i.qty), 0) INTO v_previously_returned
        FROM return_items i JOIN return_documents d ON d.id = i.return_id
        WHERE i.sales_document_line_id = item.sales_document_line_id AND d.status = 'CONFIRMED';
      SELECT sum(qty) INTO v_in_this_return FROM return_items
       WHERE return_id = r.id AND sales_document_line_id = item.sales_document_line_id;
      IF v_previously_returned + v_in_this_return > v_sale.qty THEN
        RAISE EXCEPTION 'Tổng số đã trả vượt số lượng trên dòng bán gốc.';
      END IF;

      -- Lịch sử cũ chưa có dòng bán gốc. Sổ kho vẫn chặn trả vượt
      -- tổng số đã bán của lô, kể cả khi đã có phiếu trả cũ.
      SELECT coalesce(sum(qty), 0) INTO v_original_qty FROM stock_movements
       WHERE batch_id = item.batch_id AND movement_kind = 'OUT_SALE';
      SELECT coalesce(sum(qty), 0) INTO v_previously_returned FROM stock_movements
       WHERE batch_id = item.batch_id AND movement_kind = 'IN_RETURN' AND from_location_id IS NULL;
      IF v_previously_returned + item.qty > v_original_qty THEN
        RAISE EXCEPTION 'Số lượng trả vượt tổng số đã bán của lô hàng.';
      END IF;

      IF v_debt.id IS NOT NULL AND v_debt.status <> 'CANCELLED' THEN
        SELECT sum(line_total) INTO v_doc_subtotal FROM sales_document_lines WHERE document_id = v_sale.document_id;
        v_net := greatest(v_doc_subtotal - v_sale.discount_amount, 0);
        -- Tính chênh lệch giữa hai tổng đã làm tròn để trả nhiều lần vẫn
        -- khớp tiền ban đầu. Trong phiếu hiện tại chỉ cộng các dòng đã xử lý.
        SELECT coalesce(sum(i.qty * l.unit_price), 0) INTO v_prior_value
          FROM return_items i JOIN return_documents d ON d.id = i.return_id
          JOIN sales_document_lines l ON l.id = i.sales_document_line_id
         WHERE l.document_id = v_sale.document_id AND (
           d.status = 'CONFIRMED' OR
           (d.id = r.id AND (i.batch_id, i.id) < (item.batch_id, item.id))
         );
        v_credit := coalesce(
          round((v_prior_value + item.qty * v_sale.unit_price) * v_net / nullif(v_doc_subtotal, 0), 2)
          - round(v_prior_value * v_net / nullif(v_doc_subtotal, 0), 2), 0);
        IF v_credit > 0 AND v_debt.amount_paid > 0 THEN
          RAISE EXCEPTION 'Khoản phải thu đã có thanh toán. Nhờ Kế toán xử lý hoàn tiền và đảo phiếu thu trước khi xác nhận trả hàng.';
        END IF;
        v_credit := least(v_credit, v_debt.amount - v_debt.amount_paid);
        IF v_credit > 0 THEN
          UPDATE partner_receivables
             SET amount = amount - v_credit,
                 status = CASE WHEN amount - v_credit = amount_paid THEN 'PAID'::balance_status
                               ELSE 'UNPAID'::balance_status END
           WHERE id = v_debt.id;
        END IF;
      ELSIF v_sale.is_credit AND v_debt.id IS NULL THEN
        RAISE EXCEPTION 'Không tìm thấy khoản phải thu của chứng từ bán gốc.';
      END IF;
      IF v_batch.ownership = 'CONSIGNED' THEN
        SELECT id INTO v_payable_id FROM supplier_payables WHERE source_line_id = item.sales_document_line_id;
        IF NOT FOUND THEN
          RAISE EXCEPTION 'Không tìm thấy khoản phải trả của dòng ký gửi đã bán.';
        END IF;
        PERFORM tvk_credit_return_payable(v_payable_id, item.qty * v_batch.unit_cost);
      END IF;
      v_kind := 'IN_RETURN';

    WHEN 'PARTNER_RETURN' THEN
      IF r.partner_id IS NULL OR v_from.location_kind IS DISTINCT FROM 'PARTNER_VIRTUAL'
         OR v_from.partner_id IS DISTINCT FROM r.partner_id
         OR v_to.location_kind IS DISTINCT FROM 'OWN_WAREHOUSE' THEN
        RAISE EXCEPTION 'Hàng đối tác trả phải đi từ kho đúng đối tác về kho TVK.';
      END IF;
      SELECT coalesce(sum(qty), 0) INTO v_original_qty FROM stock_movements
       WHERE batch_id = item.batch_id AND to_location_id = v_from.id AND movement_kind = 'OUT_CONSIGNMENT';
      SELECT coalesce(sum(qty), 0) INTO v_previously_returned FROM stock_movements
       WHERE batch_id = item.batch_id AND from_location_id = v_from.id
         AND movement_kind IN ('IN_RETURN', 'TRANSFER')
         AND to_location_id IN (SELECT id FROM locations WHERE location_kind = 'OWN_WAREHOUSE');
      IF v_previously_returned + item.qty > v_original_qty THEN
        RAISE EXCEPTION 'Số lượng trả vượt số lượng đã gửi cho đối tác.';
      END IF;
      v_kind := 'IN_RETURN';

    WHEN 'SUPPLIER_RETURN' THEN
      IF v_from.location_kind IS DISTINCT FROM 'OWN_WAREHOUSE' OR item.to_location_id IS NOT NULL THEN
        RAISE EXCEPTION 'Hàng trả nhà cung cấp phải xuất từ kho TVK.';
      END IF;
      IF r.supplier_id IS NULL OR (
        (v_batch.ownership = 'CONSIGNED' AND v_batch.supplier_id IS NOT DISTINCT FROM r.supplier_id)
        OR (v_batch.ownership = 'OWNED' AND v_batch.source_doc_type = 'PURCHASE_RECEIPT' AND EXISTS (
          SELECT 1 FROM purchase_receipts pr WHERE pr.id = v_batch.source_doc_id
            AND pr.supplier_id = r.supplier_id AND pr.status = 'CONFIRMED'
        ))
      ) IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Lô hàng không thuộc nhà cung cấp hoặc thiếu chứng từ nhập gốc.';
      END IF;
      SELECT coalesce(sum(qty), 0) INTO v_previously_returned FROM stock_movements
       WHERE batch_id = item.batch_id AND movement_kind = 'OUT_RETURN_SUPPLIER';
      IF v_previously_returned + item.qty > v_batch.qty_received THEN
        RAISE EXCEPTION 'Số lượng trả vượt số lượng đã nhận từ nhà cung cấp.';
      END IF;
      IF v_batch.ownership = 'OWNED' THEN
        v_credit := item.qty * v_batch.unit_cost;
        -- Một phiếu nhập có thể có nhiều đợt trả. Khóa tất cả trước khi
        -- giảm dần theo hạn gần nhất, kể cả khi hai phiếu trả khác lô.
        FOR v_installment IN
          SELECT id, amount, amount_paid FROM supplier_payables
           WHERE purchase_receipt_id = v_batch.source_doc_id
             AND source_kind = 'PURCHASE' AND status <> 'CANCELLED'
           ORDER BY due_date NULLS LAST, id
        LOOP
          IF v_credit > 0 AND v_installment.amount_paid > 0 THEN
            RAISE EXCEPTION 'Khoản phải trả đã có thanh toán. Nhờ Kế toán xử lý hoàn tiền và đảo phiếu chi trước khi xác nhận trả hàng.';
          END IF;
          IF v_credit > 0 AND v_installment.amount > 0 THEN
            PERFORM tvk_credit_return_payable(v_installment.id, v_credit);
            v_credit := v_credit - least(v_credit, v_installment.amount);
          END IF;
        END LOOP;
      END IF;
      v_kind := 'OUT_RETURN_SUPPLIER';
    END CASE;

    INSERT INTO stock_movements (batch_id, movement_kind, qty, from_location_id, to_location_id,
                                 ref_doc_type, ref_doc_id, created_by)
    VALUES (item.batch_id, v_kind, item.qty, item.from_location_id, item.to_location_id,
            'RETURN_DOCUMENT', r.id, r.created_by);
  END LOOP;

  UPDATE return_documents SET status = 'CONFIRMED' WHERE id = r.id;
END $$;

-- Lập hóa đơn sau khi đã trả hàng cũng cần xử lý số lượng trước.
-- RPC 0048 khóa dòng bán trước khi thêm dòng hóa đơn, cùng khóa với trả hàng.
CREATE FUNCTION public.tvk_guard_vat_returned_line() RETURNS trigger
LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM return_items i JOIN return_documents d ON d.id = i.return_id
    WHERE i.sales_document_line_id = NEW.sales_document_line_id AND d.status = 'CONFIRMED'
  ) THEN
    RAISE EXCEPTION 'Dòng bán đã có hàng trả lại. Hãy xử lý số lượng còn bán trước khi lập hóa đơn GTGT.';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER trg_guard_vat_returned_line BEFORE INSERT ON public.vat_invoice_lines
  FOR EACH ROW EXECUTE FUNCTION public.tvk_guard_vat_returned_line();
REVOKE EXECUTE ON FUNCTION public.tvk_guard_vat_returned_line() FROM PUBLIC, anon, authenticated;

-- C. Lấy số đã gửi từ sổ kho. Dùng giá chuyển giao của phiếu khớp
-- chứng từ/lô, kể cả khi một lô có nhiều dòng trên cùng phiếu.
CREATE OR REPLACE VIEW public.v_consignment_flow_by_line
WITH (security_invoker = true) AS
WITH prices AS (
  SELECT slip_id, batch_id, sum(qty * transfer_price) / nullif(sum(qty), 0) AS transfer_price
  FROM public.consignment_out_items GROUP BY slip_id, batch_id
)
SELECT p.business_line_id, sum(m.qty)::bigint AS sent_qty,
       coalesce(sum(m.qty * pr.transfer_price), 0)::numeric(15,2) AS sent_value
FROM public.stock_movements m
JOIN public.locations l ON l.id = m.to_location_id AND l.partner_id IS NOT NULL
JOIN public.stock_batches b ON b.id = m.batch_id
JOIN public.products p ON p.id = b.product_id
LEFT JOIN prices pr ON m.ref_doc_type = 'CONSIGNMENT_OUT' AND pr.slip_id = m.ref_doc_id AND pr.batch_id = m.batch_id
WHERE m.movement_kind = 'OUT_CONSIGNMENT'
GROUP BY p.business_line_id;

CREATE OR REPLACE VIEW public.v_partner_consignment_by_line
WITH (security_invoker = true) AS
WITH lines AS (
  SELECT business_line_id FROM public.products
  UNION SELECT business_line_id FROM public.partner_receivables
),
sent AS (
  SELECT l.partner_id, p.business_line_id, SUM(m.qty)::bigint AS qty
  FROM public.stock_movements m
  JOIN public.locations l ON l.id = m.to_location_id
  JOIN public.stock_batches b ON b.id = m.batch_id
  JOIN public.products p ON p.id = b.product_id
  WHERE m.movement_kind = 'OUT_CONSIGNMENT'
  GROUP BY l.partner_id, p.business_line_id
),
consumed AS (
  SELECT l.partner_id, p.business_line_id, SUM(m.qty)::bigint AS qty
  FROM public.stock_movements m
  JOIN public.locations l ON l.id = m.from_location_id
  JOIN public.stock_batches b ON b.id = m.batch_id
  JOIN public.products p ON p.id = b.product_id
  WHERE m.movement_kind = 'OUT_SALE'
  GROUP BY l.partner_id, p.business_line_id
),
returned AS (
  SELECT lf.partner_id, p.business_line_id, SUM(m.qty)::bigint AS qty
  FROM public.stock_movements m
  JOIN public.locations lf ON lf.id = m.from_location_id
  JOIN public.locations lt ON lt.id = m.to_location_id AND lt.location_kind = 'OWN_WAREHOUSE'
  JOIN public.stock_batches b ON b.id = m.batch_id
  JOIN public.products p ON p.id = b.product_id
  WHERE m.movement_kind IN ('TRANSFER', 'IN_RETURN')
  GROUP BY lf.partner_id, p.business_line_id
),
still AS (
  SELECT l.partner_id, p.business_line_id, SUM(bl.qty)::bigint AS qty
  FROM public.batch_locations bl
  JOIN public.locations l ON l.id = bl.location_id
  JOIN public.stock_batches b ON b.id = bl.batch_id
  JOIN public.products p ON p.id = b.product_id
  WHERE l.partner_id IS NOT NULL
  GROUP BY l.partner_id, p.business_line_id
),
adjusted AS (
  SELECT COALESCE(lt.partner_id, lf.partner_id) AS partner_id,
         p.business_line_id,
         SUM(CASE WHEN lt.partner_id IS NOT NULL THEN m.qty ELSE -m.qty END)::bigint AS qty
  FROM public.stock_movements m
  LEFT JOIN public.locations lf ON lf.id = m.from_location_id
  LEFT JOIN public.locations lt ON lt.id = m.to_location_id
  JOIN public.stock_batches b ON b.id = m.batch_id
  JOIN public.products p ON p.id = b.product_id
  WHERE m.movement_kind = 'ADJUSTMENT'
    AND (lf.partner_id IS NOT NULL OR lt.partner_id IS NOT NULL)
  GROUP BY COALESCE(lt.partner_id, lf.partner_id), p.business_line_id
),
recv AS (
  SELECT partner_id, business_line_id,
         SUM(amount - amount_paid)::numeric(15,2) AS outstanding
  FROM public.partner_receivables
  WHERE status IN ('UNPAID', 'PARTIAL')
  GROUP BY partner_id, business_line_id
)
SELECT pt.id AS partner_id,
       bln.business_line_id,
       COALESCE(s.qty, 0)::bigint AS qty_sent,
       COALESCE(c.qty, 0)::bigint AS qty_consumed,
       COALESCE(r.qty, 0)::bigint AS qty_returned,
       COALESCE(st.qty, 0)::bigint AS qty_still_at_partner,
       COALESCE(rv.outstanding, 0)::numeric(15,2) AS receivable_outstanding,
       COALESCE(adj.qty, 0)::bigint AS qty_adjusted,
       pt.name AS partner_name
FROM public.partners pt
CROSS JOIN lines bln
LEFT JOIN sent s ON s.partner_id = pt.id AND s.business_line_id IS NOT DISTINCT FROM bln.business_line_id
LEFT JOIN consumed c ON c.partner_id = pt.id AND c.business_line_id IS NOT DISTINCT FROM bln.business_line_id
LEFT JOIN returned r ON r.partner_id = pt.id AND r.business_line_id IS NOT DISTINCT FROM bln.business_line_id
LEFT JOIN still st ON st.partner_id = pt.id AND st.business_line_id IS NOT DISTINCT FROM bln.business_line_id
LEFT JOIN adjusted adj ON adj.partner_id = pt.id AND adj.business_line_id IS NOT DISTINCT FROM bln.business_line_id
LEFT JOIN recv rv ON rv.partner_id = pt.id AND rv.business_line_id IS NOT DISTINCT FROM bln.business_line_id
WHERE COALESCE(s.qty, 0) <> 0
   OR COALESCE(c.qty, 0) <> 0
   OR COALESCE(r.qty, 0) <> 0
   OR COALESCE(st.qty, 0) <> 0
   OR COALESCE(adj.qty, 0) <> 0
   OR COALESCE(rv.outstanding, 0) <> 0;


-- F/C. Đối chiếu hàng thuộc NCC ở cả kho TVK và kho đối tác.
-- Số đã bán là xuất bán trừ hàng khách mang trả lại. Giữ các cột cũ
-- và thêm cột mới cuối view để các màn hình cũ vẫn đọc được.
CREATE VIEW public.v_supplier_consignment_by_line WITH (security_invoker = true) AS
WITH lot_movements AS (
  SELECT m.batch_id,
         sum(m.qty) FILTER (WHERE m.movement_kind = 'OUT_SALE') AS sold,
         sum(m.qty) FILTER (WHERE m.movement_kind = 'IN_RETURN' AND m.from_location_id IS NULL) AS customer_returned,
         sum(m.qty) FILTER (WHERE m.movement_kind = 'OUT_RETURN_SUPPLIER') AS returned,
         sum(CASE WHEN m.to_location_id IS NULL THEN -m.qty
                  WHEN m.from_location_id IS NULL THEN m.qty ELSE 0 END)
           FILTER (WHERE m.movement_kind = 'ADJUSTMENT') AS adjusted
  FROM public.stock_movements m GROUP BY m.batch_id
), lot_stock AS (
  SELECT bl.batch_id,
         sum(bl.qty) FILTER (WHERE l.location_kind = 'OWN_WAREHOUSE') AS own_stock,
         sum(bl.qty) FILTER (WHERE l.location_kind = 'PARTNER_VIRTUAL') AS partner_stock
  FROM public.batch_locations bl JOIN public.locations l ON l.id = bl.location_id
  GROUP BY bl.batch_id
), stock AS (
  SELECT b.supplier_id, p.business_line_id, sum(b.qty_received) AS received,
         sum(coalesce(m.sold, 0) - coalesce(m.customer_returned, 0))::bigint AS sold,
         sum(m.returned)::bigint AS returned, sum(m.adjusted)::bigint AS adjusted,
         sum(bs.own_stock)::bigint AS own_stock, sum(bs.partner_stock)::bigint AS partner_stock
  FROM public.stock_batches b JOIN public.products p ON p.id = b.product_id
  LEFT JOIN lot_movements m ON m.batch_id = b.id
  LEFT JOIN lot_stock bs ON bs.batch_id = b.id
  WHERE b.ownership = 'CONSIGNED'
  GROUP BY b.supplier_id, p.business_line_id
), debt AS (
  SELECT supplier_id, business_line_id, sum(amount - amount_paid) AS outstanding
  FROM public.supplier_payables WHERE status IN ('UNPAID', 'PARTIAL')
  GROUP BY supplier_id, business_line_id
), keys AS (
  SELECT supplier_id, business_line_id FROM stock
  UNION SELECT supplier_id, business_line_id FROM debt
)
SELECT k.supplier_id, s.name AS supplier_name, k.business_line_id,
       coalesce(st.received, 0)::bigint AS qty_received,
       coalesce(st.sold, 0)::bigint AS qty_sold,
       coalesce(st.returned, 0)::bigint AS qty_returned,
       coalesce(st.own_stock, 0)::bigint AS qty_on_hand_own_wh,
       coalesce(d.outstanding, 0) AS payable_outstanding,
       coalesce(st.partner_stock, 0)::bigint AS qty_on_hand_partners,
       coalesce(st.adjusted, 0)::bigint AS qty_adjusted
FROM keys k JOIN public.suppliers s ON s.id = k.supplier_id
LEFT JOIN stock st ON st.supplier_id = k.supplier_id AND st.business_line_id IS NOT DISTINCT FROM k.business_line_id
LEFT JOIN debt d ON d.supplier_id = k.supplier_id AND d.business_line_id IS NOT DISTINCT FROM k.business_line_id;
REVOKE ALL ON public.v_supplier_consignment_by_line FROM PUBLIC, anon;
GRANT SELECT ON public.v_supplier_consignment_by_line TO authenticated;

CREATE OR REPLACE VIEW public.v_supplier_consignment WITH (security_invoker = true) AS
SELECT s.id AS supplier_id, s.name AS supplier_name,
       coalesce(sum(v.qty_received), 0)::bigint AS qty_received,
       coalesce(sum(v.qty_sold), 0)::bigint AS qty_sold,
       coalesce(sum(v.qty_returned), 0)::bigint AS qty_returned,
       coalesce(sum(v.qty_on_hand_own_wh), 0)::bigint AS qty_on_hand_own_wh,
       coalesce(sum(v.payable_outstanding), 0) AS payable_outstanding,
       coalesce(sum(v.qty_on_hand_partners), 0)::bigint AS qty_on_hand_partners,
       coalesce(sum(v.qty_adjusted), 0)::bigint AS qty_adjusted
FROM public.suppliers s
LEFT JOIN public.v_supplier_consignment_by_line v ON v.supplier_id = s.id
GROUP BY s.id, s.name;

-- B. Gắn dòng chi vận hành đã ghi cho cùng phiếu DV để tính chi phí
-- một lần trong lãi quản trị, vẫn giữ dòng chi thực tế trên sổ quỹ.
ALTER TABLE public.cash_movements ADD COLUMN service_purchase_id uuid REFERENCES public.service_purchases(id);
ALTER TABLE public.cash_movements ADD CONSTRAINT chk_cash_service_purchase
  CHECK (service_purchase_id IS NULL OR (movement_kind = 'OPERATING' AND amount < 0));

-- Nối các ghi chú cũ có đúng một mã DV, cùng khoản mục và đúng số tiền.
WITH matches AS (
  SELECT m.id, (array_agg(d.id))[1] AS service_id
  FROM public.cash_movements m
  JOIN public.cash_categories c ON c.id = m.category_id
  JOIN public.service_purchases d ON d.expense_category_code = c.code
    AND d.status = 'CONFIRMED' AND d.total_amount = -m.amount
    AND d.doc_code = ANY(regexp_split_to_array(upper(coalesce(m.note, '')), '[^A-Z0-9-]+'))
  WHERE m.movement_kind = 'OPERATING' AND m.amount < 0 AND NOT m.is_cancelled
  GROUP BY m.id HAVING count(*) = 1
)
UPDATE public.cash_movements m SET service_purchase_id = matches.service_id
FROM matches WHERE m.id = matches.id;

CREATE FUNCTION public.record_operating_cash_movement(
  p_fund_id uuid, p_category_id uuid, p_amount numeric, p_movement_date date,
  p_note text, p_service_doc_code text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_id uuid;
  v_service_id uuid;
BEGIN
  IF current_app_role() IS DISTINCT FROM 'OWNER' THEN
    RAISE EXCEPTION 'Chỉ Chủ cửa hàng mới được ghi nhận thu/chi vận hành.';
  END IF;
  IF nullif(btrim(p_service_doc_code), '') IS NOT NULL THEN
    SELECT d.id INTO v_service_id FROM service_purchases d
     JOIN cash_categories c ON c.code = d.expense_category_code
     WHERE d.doc_code = upper(btrim(p_service_doc_code)) AND d.status = 'CONFIRMED'
       AND c.id = p_category_id AND c.kind = 'OUT' AND p_amount <= d.total_amount;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Hãy chọn phiếu dịch vụ đã xác nhận cùng khoản mục, có tổng tiền ít nhất bằng khoản chi.';
    END IF;
  END IF;
  v_id := record_operating_cash_movement(p_fund_id, p_category_id, p_amount, p_movement_date, p_note);
  IF v_service_id IS NOT NULL THEN
    UPDATE cash_movements SET service_purchase_id = v_service_id WHERE id = v_id;
  END IF;
  RETURN v_id;
END $$;
REVOKE ALL ON FUNCTION public.record_operating_cash_movement(uuid, uuid, numeric, date, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_operating_cash_movement(uuid, uuid, numeric, date, text, text) TO authenticated;

DO $$
BEGIN
  IF has_column_privilege('authenticated', 'public.partner_receivables', 'amount', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.supplier_payables', 'supplier_id', 'UPDATE')
     OR NOT has_column_privilege('authenticated', 'public.partner_receivables', 'due_date', 'UPDATE')
     OR has_function_privilege('authenticated', 'public.tvk_credit_return_payable(uuid,numeric)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Kiểm tra 0049: quyền ghi công nợ sai.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conrelid = 'public.sales_documents'::regclass
      AND conname = 'chk_sales_discount_goods'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.return_items'::regclass
      AND tgname = 'trg_tvk_guard_document_line' AND tgenabled <> 'D'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.payments'::regclass
      AND tgname = 'trg_payments_validate_insert' AND tgenabled <> 'D'
  ) THEN
    RAISE EXCEPTION 'Kiểm tra 0049: thiếu bảo vệ chứng từ hoặc thanh toán.';
  END IF;
END $$;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.sales_documents
    WHERE discount_amount < 0 OR (status = 'CONFIRMED' AND discount_amount > subtotal)
  ) THEN
    RAISE NOTICE 'Có chứng từ cũ có giảm giá sai. Ràng buộc vẫn áp dụng khi ghi mới.';
  ELSE
    ALTER TABLE public.sales_documents VALIDATE CONSTRAINT chk_sales_discount_goods;
  END IF;
END $$;

COMMIT;
