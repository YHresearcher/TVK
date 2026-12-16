-- Chạy trên cơ sở dữ liệu thử nghiệm đã áp dụng 0049.
\set ON_ERROR_STOP on
BEGIN;

CREATE FUNCTION pg_temp.expect_message(statement text, expected text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE statement;
  EXCEPTION WHEN OTHERS THEN
    IF strpos(SQLERRM, expected) = 0 THEN
      RAISE EXCEPTION 'Expected %, got %', expected, SQLERRM;
    END IF;
    RETURN;
  END;
  RAISE EXCEPTION 'Expected error: %', expected;
END $$;

DO $$
DECLARE
  v_owner uuid := (SELECT id FROM profiles WHERE role = 'OWNER' AND is_active ORDER BY id LIMIT 1);
  v_sales uuid := (SELECT id FROM profiles WHERE role = 'SALES' AND is_active ORDER BY id LIMIT 1);
  v_accounting uuid := (SELECT id FROM profiles WHERE role = 'ACCOUNTING' AND is_active ORDER BY id LIMIT 1);
  v_line uuid := (SELECT id FROM business_lines WHERE code = 'AUTO_PARTS');
  v_oil uuid := (SELECT id FROM business_lines WHERE code = 'OIL');
  v_prefix text := 'PROBE-' || gen_random_uuid()::text;
  v_today date := (now() AT TIME ZONE 'Asia/Ho_Chi_Minh')::date;
  v_partner uuid;
  v_supplier uuid;
  v_wh uuid;
  v_partner_wh uuid;
  v_product uuid;
  v_oil_product uuid;
  v_batch uuid;
  v_oil_batch uuid;
  v_receipt uuid;
  v_debt uuid;
  v_payable uuid;
  v_order uuid;
  v_sale uuid;
  v_sale_line uuid;
  v_return uuid;
  v_invoice uuid;
  v_invoice_new uuid;
  v_affected integer;
  v_service uuid;
  v_category uuid;
  v_fund uuid;
BEGIN
  IF v_owner IS NULL OR v_sales IS NULL OR v_accounting IS NULL THEN
    RAISE EXCEPTION 'Các phép thử cần tài khoản mẫu Chủ cửa hàng, Bán hàng và Kế toán.';
  END IF;
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);
  INSERT INTO partners (name, payment_days) VALUES (v_prefix, 30) RETURNING id INTO v_partner;
  INSERT INTO suppliers (name) VALUES (v_prefix) RETURNING id INTO v_supplier;
  INSERT INTO locations (name) VALUES (v_prefix) RETURNING id INTO v_wh;
  v_partner_wh := ensure_partner_location(v_partner);
  INSERT INTO products (sku, name, business_line_id)
    VALUES (v_prefix, v_prefix, v_line) RETURNING id INTO v_product;
  INSERT INTO purchase_receipts (supplier_id, warehouse_id, business_line_id, receipt_date, vat_rate)
    VALUES (v_supplier, v_wh, v_line, v_today - 1, 0) RETURNING id INTO v_receipt;
  INSERT INTO purchase_receipt_items (receipt_id, product_id, qty, unit_cost)
    VALUES (v_receipt, v_product, 300, 5);
  PERFORM confirm_purchase_receipt(v_receipt);
  SELECT id INTO v_batch FROM stock_batches WHERE source_doc_id = v_receipt;
  SELECT id INTO v_payable FROM supplier_payables WHERE purchase_receipt_id = v_receipt;

  INSERT INTO sales_orders (partner_id) VALUES (v_partner) RETURNING id INTO v_order;
  INSERT INTO sales_documents (doc_code, doc_kind, sales_order_id, partner_id, business_line_id, doc_date)
    VALUES (v_prefix || '-sale-1', 'BH', v_order, v_partner, v_line, v_today) RETURNING id INTO v_sale;
  INSERT INTO sales_document_lines (document_id, product_id, batch_id, from_location_id, qty, unit_price)
    VALUES (v_sale, v_product, v_batch, v_wh, 100, 10) RETURNING id INTO v_sale_line;
  PERFORM confirm_sales_document(v_sale);

  -- Ngày chứng từ gốc + 30 và người sửa hạn. Bán hàng thấy khoản nợ
  -- nhưng không có quyền sửa hạn, kể cả khi đã được cấp quyền cột.
  INSERT INTO partner_receivables (source_document_id, partner_id, amount)
    VALUES (v_sale, v_partner, 1000) RETURNING id INTO v_debt;
  IF (SELECT due_date FROM partner_receivables WHERE id = v_debt) <> v_today + 30 THEN
    RAISE EXCEPTION 'Hạn mặc định không đúng.';
  END IF;
  PERFORM set_config('request.jwt.claim.sub', v_sales::text, true);
  SET LOCAL ROLE authenticated;
  UPDATE partner_receivables SET due_date = v_today + 40 WHERE id = v_debt;
  GET DIAGNOSTICS v_affected = ROW_COUNT;
  IF v_affected <> 0 THEN RAISE EXCEPTION 'Bán hàng đã sửa được hạn phải thu.'; END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.sub', v_accounting::text, true);
  SET LOCAL ROLE authenticated;
  UPDATE partner_receivables SET due_date = v_today + 40 WHERE id = v_debt;
  IF NOT EXISTS (SELECT 1 FROM partner_receivables WHERE id = v_debt AND due_date = v_today + 40
      AND terms_changed_by = v_accounting AND terms_changed_at IS NOT NULL AND previous_due_date = v_today + 30) THEN
    RAISE EXCEPTION 'Thiếu thông tin người sửa, thời điểm hoặc hạn trước/sau.';
  END IF;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.sub', v_owner::text, true);

  -- Đã bán 100, đã trả 2, ghi một hóa đơn cho 98. Lần ghi thêm 1 phải bị chặn.
  INSERT INTO return_documents (return_kind, partner_id, business_line_id, return_date)
    VALUES ('CUSTOMER_RETURN', v_partner, v_line, v_today) RETURNING id INTO v_return;
  INSERT INTO return_items (return_id, batch_id, to_location_id, qty, sales_document_line_id)
    VALUES (v_return, v_batch, v_wh, 1, v_sale_line), (v_return, v_batch, v_wh, 1, v_sale_line);
  PERFORM confirm_return_document(v_return);
  IF (SELECT qty_invoiceable FROM v_vat_line_quantities WHERE sales_line_id = v_sale_line) <> 98 THEN
    RAISE EXCEPTION 'Số còn được xuất hóa đơn phải là 98.';
  END IF;
  v_invoice := create_vat_invoice(v_partner, v_prefix || '-1', 'T', v_today, NULL, ARRAY[v_sale_line], v_partner, ARRAY[98]);
  IF NOT EXISTS (SELECT 1 FROM vat_invoice_lines WHERE vat_invoice_id = v_invoice AND qty = 98 AND amount = 980) THEN
    RAISE EXCEPTION 'Hóa đơn đầu tiên phải có 98 đơn vị và tổng 980 đồng.';
  END IF;
  PERFORM pg_temp.expect_message(format(
    'SELECT create_vat_invoice(%L,%L,%L,%L,NULL,ARRAY[%L::uuid],%L,ARRAY[1])',
    v_partner, v_prefix || '-2', 'T', v_today, v_sale_line, v_partner), 'vượt số còn được xuất');

  -- Đã xuất đủ 100, hủy trước khi xác nhận trả 2, sau đó xuất lại 98.
  INSERT INTO sales_documents (doc_code, doc_kind, sales_order_id, partner_id, business_line_id, doc_date)
    VALUES (v_prefix || '-sale-2', 'BH', v_order, v_partner, v_line, v_today) RETURNING id INTO v_sale;
  INSERT INTO sales_document_lines (document_id, product_id, batch_id, from_location_id, qty, unit_price)
    VALUES (v_sale, v_product, v_batch, v_wh, 100, 10) RETURNING id INTO v_sale_line;
  PERFORM confirm_sales_document(v_sale);
  v_invoice := create_vat_invoice(v_partner, v_prefix || '-3', 'T', v_today, NULL, ARRAY[v_sale_line], v_partner);
  IF NOT EXISTS (SELECT 1 FROM vat_invoice_lines WHERE vat_invoice_id = v_invoice AND qty = 100) THEN
    RAISE EXCEPTION 'Hóa đơn gốc phải có 100 đơn vị.';
  END IF;
  INSERT INTO return_documents (return_kind, partner_id, business_line_id, return_date)
    VALUES ('CUSTOMER_RETURN', v_partner, v_line, v_today) RETURNING id INTO v_return;
  INSERT INTO return_items (return_id, batch_id, to_location_id, qty, sales_document_line_id)
    VALUES (v_return, v_batch, v_wh, 2, v_sale_line);
  PERFORM pg_temp.expect_message(format('SELECT confirm_return_document(%L)', v_return),
    'hủy hóa đơn, xác nhận trả hàng, rồi lập hóa đơn mới');
  PERFORM cancel_vat_invoice(v_invoice);
  PERFORM confirm_return_document(v_return);
  PERFORM pg_temp.expect_message(format(
    'SELECT create_vat_invoice(%L,%L,%L,%L,NULL,ARRAY[%L::uuid],%L)',
    v_partner, v_prefix || '-3', 'T', v_today, v_sale_line, v_partner), 'duplicate key');
  v_invoice_new := create_vat_invoice(v_partner, v_prefix || '-4', 'T', v_today, NULL, ARRAY[v_sale_line], v_partner);
  IF NOT EXISTS (SELECT 1 FROM vat_invoice_lines WHERE vat_invoice_id = v_invoice_new AND qty = 98 AND is_active)
    OR NOT EXISTS (SELECT 1 FROM vat_invoices h JOIN vat_invoice_lines i ON i.vat_invoice_id = h.id
      WHERE h.id = v_invoice AND h.status = 'CANCELLED' AND h.cancelled_by = v_owner
        AND h.cancelled_at IS NOT NULL AND i.qty = 100 AND NOT i.is_active) THEN
    RAISE EXCEPTION 'Thiếu hóa đơn mới hoặc lịch sử hóa đơn đã hủy.';
  END IF;

  -- Có thể xuất từng phần, luôn chặn số lượng vượt phần còn lại.
  PERFORM cancel_vat_invoice(v_invoice_new);
  PERFORM create_vat_invoice(v_partner, v_prefix || '-5', 'T', v_today, NULL, ARRAY[v_sale_line], v_partner, ARRAY[40]);
  PERFORM pg_temp.expect_message(format(
    'SELECT create_vat_invoice(%L,%L,%L,%L,NULL,ARRAY[%L::uuid],%L,ARRAY[59])',
    v_partner, v_prefix || '-6', 'T', v_today, v_sale_line, v_partner), 'vượt số còn được xuất');
  PERFORM create_vat_invoice(v_partner, v_prefix || '-6', 'T', v_today, NULL, ARRAY[v_sale_line], v_partner, ARRAY[58]);
  IF NOT EXISTS (SELECT 1 FROM v_vat_line_quantities WHERE sales_line_id = v_sale_line
      AND qty_invoiced = 98 AND qty_invoiceable = 0) THEN
    RAISE EXCEPTION 'Số lượng trên nhiều hóa đơn không khớp.';
  END IF;
  FOR v_invoice IN SELECT vat_invoice_id FROM vat_invoice_lines WHERE sales_document_line_id = v_sale_line AND is_active LOOP
    PERFORM cancel_vat_invoice(v_invoice);
  END LOOP;

  -- F1. Bút toán cũ không biết dòng bán. Các dòng mới vẫn phải cộng gộp theo lô.
  INSERT INTO stock_movements (batch_id, movement_kind, qty, to_location_id)
    VALUES (v_batch, 'IN_RETURN', 193, v_wh);
  INSERT INTO return_documents (return_kind, partner_id, business_line_id, return_date)
    VALUES ('CUSTOMER_RETURN', v_partner, v_line, v_today) RETURNING id INTO v_return;
  INSERT INTO return_items (return_id, batch_id, to_location_id, qty, sales_document_line_id)
    VALUES (v_return, v_batch, v_wh, 2, v_sale_line), (v_return, v_batch, v_wh, 2, v_sale_line);
  PERFORM pg_temp.expect_message(format('SELECT confirm_return_document(%L)', v_return), 'vượt tổng số đã bán');

  INSERT INTO stock_movements (batch_id, movement_kind, qty, from_location_id, to_location_id)
    VALUES (v_batch, 'OUT_CONSIGNMENT', 3, v_wh, v_partner_wh);
  INSERT INTO stock_movements (batch_id, movement_kind, qty, to_location_id)
    VALUES (v_batch, 'ADJUSTMENT', 1, v_partner_wh);
  INSERT INTO return_documents (return_kind, partner_id, business_line_id, return_date)
    VALUES ('PARTNER_RETURN', v_partner, v_line, v_today) RETURNING id INTO v_return;
  INSERT INTO return_items (return_id, batch_id, from_location_id, to_location_id, qty)
    VALUES (v_return, v_batch, v_partner_wh, v_wh, 2), (v_return, v_batch, v_partner_wh, v_wh, 2);
  PERFORM pg_temp.expect_message(format('SELECT confirm_return_document(%L)', v_return), 'vượt số lượng đã gửi');

  INSERT INTO stock_movements (batch_id, movement_kind, qty, to_location_id)
    VALUES (v_batch, 'ADJUSTMENT', 10, v_wh);
  INSERT INTO return_documents (return_kind, supplier_id, business_line_id, return_date)
    VALUES ('SUPPLIER_RETURN', v_supplier, v_line, v_today) RETURNING id INTO v_return;
  INSERT INTO return_items (return_id, batch_id, from_location_id, qty)
    VALUES (v_return, v_batch, v_wh, 150), (v_return, v_batch, v_wh, 151);
  PERFORM pg_temp.expect_message(format('SELECT confirm_return_document(%L)', v_return), 'vượt số lượng đã nhận');

  -- F2. Giá trị trả 10, chỉ còn 6 công nợ. Giao dịch không được ghi một phần.
  UPDATE supplier_payables SET amount = 6, amount_before_tax = 6, amount_vat = 0 WHERE id = v_payable;
  INSERT INTO return_documents (return_kind, supplier_id, business_line_id, return_date)
    VALUES ('SUPPLIER_RETURN', v_supplier, v_line, v_today) RETURNING id INTO v_return;
  INSERT INTO return_items (return_id, batch_id, from_location_id, qty)
    VALUES (v_return, v_batch, v_wh, 1), (v_return, v_batch, v_wh, 1);
  PERFORM pg_temp.expect_message(format('SELECT confirm_return_document(%L)', v_return), 'Công nợ phiếu nhập còn thiếu');
  IF (SELECT amount FROM supplier_payables WHERE id = v_payable) <> 6
    OR EXISTS (SELECT 1 FROM stock_movements WHERE ref_doc_id = v_return)
    OR (SELECT status FROM return_documents WHERE id = v_return) <> 'DRAFT' THEN
    RAISE EXCEPTION 'Phiếu bị chặn đã làm thay đổi công nợ hoặc kho.';
  END IF;

  -- D1. Chứng từ ghi lùi ngày vẫn phải kiểm tra hạn dầu theo ngày hiện tại.
  INSERT INTO products (sku, name, business_line_id)
    VALUES (v_prefix || '-OIL', v_prefix, v_oil) RETURNING id INTO v_oil_product;
  INSERT INTO stock_batches (product_id, ownership, unit_cost, qty_received, expiry_date)
    VALUES (v_oil_product, 'OWNED', 1, 1, v_today - 1) RETURNING id INTO v_oil_batch;
  INSERT INTO stock_movements (batch_id, movement_kind, qty, to_location_id) VALUES (v_oil_batch, 'IN_PURCHASE', 1, v_wh);
  INSERT INTO sales_documents (doc_code, doc_kind, sales_order_id, partner_id, business_line_id, doc_date)
    VALUES (v_prefix || '-sale-oil', 'BH', v_order, v_partner, v_oil, v_today - 2) RETURNING id INTO v_sale;
  INSERT INTO sales_document_lines (document_id, product_id, batch_id, from_location_id, qty, unit_price)
    VALUES (v_sale, v_oil_product, v_oil_batch, v_wh, 1, 10);
  PERFORM pg_temp.expect_message(format('SELECT confirm_sales_document(%L)', v_sale), 'hết hạn');

  -- B4. Mỗi lần ghi riêng lẻ có thể nhỏ hơn tổng DV, tổng cộng vẫn phải bị chặn.
  SELECT id INTO v_category FROM cash_categories WHERE code = 'CHI_VAN_CHUYEN';
  INSERT INTO cash_funds (name, kind) VALUES (v_prefix, 'BANK') RETURNING id INTO v_fund;
  INSERT INTO service_purchases (doc_code, supplier_id, expense_category_code, business_line_id, receipt_date, vat_rate)
    VALUES (upper(v_prefix || '-DV'), v_supplier, 'CHI_VAN_CHUYEN', v_line, v_today, 0) RETURNING id INTO v_service;
  INSERT INTO service_purchase_lines (purchase_id, description, qty, unit_price)
    VALUES (v_service, v_prefix, 1, 1000);
  PERFORM confirm_service_purchase(v_service);
  PERFORM record_operating_cash_movement(v_fund, v_category, 600, v_today, NULL, v_prefix || '-DV');
  PERFORM pg_temp.expect_message(format(
    'SELECT record_operating_cash_movement(%L,%L,500,%L,NULL,%L)',
    v_fund, v_category, v_today, v_prefix || '-DV'), 'Tổng tiền chi gắn với phiếu dịch vụ');
  PERFORM record_operating_cash_movement(v_fund, v_category, 400, v_today, NULL, v_prefix || '-DV');
END $$;

ROLLBACK;
