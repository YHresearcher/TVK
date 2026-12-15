-- 0048: Chặn thu/chi vượt công nợ và sửa trực tiếp chứng từ đã chốt.
BEGIN;

-- 0003: Tài khoản đã tắt không có vai trò để ghi dữ liệu.
create or replace function public.current_app_role() returns public.app_role
language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid() and is_active
$$;

-- 0028: Khoá số dư trước khi phân bổ; số đã trả vẫn tính từ phân bổ.
-- FOR NO KEY UPDATE tuần tự hoá ghi số dư và tương thích với khóa
-- KEY SHARE khi các khoá ngoại của phiếu thu/chi tham chiếu công nợ.
CREATE OR REPLACE FUNCTION public.apply_payment_to_balance()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_settlement record;
  v_lines public.settlement_lines[];
  v_line public.settlement_lines;
  v_alloc numeric(15,4);
  v_mirror record;
  v_line_id uuid;
  v_orig record;
  v_alloc_count integer;
  v_target_amount numeric;
  v_already_paid numeric;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.reversal_of_id IS NOT NULL THEN
      -- Phiếu đảo: tạo phân bổ gương ÂM cho từng phân bổ gốc, rồi
      -- tính lại số dư từ phân bổ (P4a: không trừ trực tiếp nữa).
      SELECT * INTO v_orig FROM public.payments WHERE id = NEW.reversal_of_id FOR UPDATE;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Không tìm thấy phiếu thanh toán gốc %', NEW.reversal_of_id;
      END IF;
      IF v_orig.reversal_of_id IS NOT NULL THEN
        RAISE EXCEPTION 'Không được đảo một bút toán đảo.';
      END IF;
      IF EXISTS (SELECT 1 FROM public.payments WHERE reversal_of_id = NEW.reversal_of_id AND id <> NEW.id) THEN
        RAISE EXCEPTION 'Phiếu % đã được đảo trước đó.', v_orig.doc_code;
      END IF;
      IF NEW.amount <> v_orig.amount THEN
        RAISE EXCEPTION 'Số tiền đảo (%) phải bằng đúng số tiền phiếu gốc % (%).',
          NEW.amount, v_orig.doc_code, v_orig.amount;
      END IF;
      IF NEW.payment_kind = v_orig.payment_kind THEN
        RAISE EXCEPTION 'Bút toán đảo phải có chiều tiền ngược lại với phiếu gốc.';
      END IF;
      IF NEW.payable_id IS DISTINCT FROM v_orig.payable_id
         OR NEW.receivable_id IS DISTINCT FROM v_orig.receivable_id
         OR NEW.settlement_id IS DISTINCT FROM v_orig.settlement_id THEN
        RAISE EXCEPTION 'Bút toán đảo phải gắn đúng công nợ/đợt đối soát của phiếu gốc.';
      END IF;
      IF NEW.fund_id IS DISTINCT FROM v_orig.fund_id THEN
        RAISE EXCEPTION 'Bút toán đảo phải dùng cùng quỹ tiền với phiếu gốc.';
      END IF;

      SELECT count(*) INTO v_alloc_count
        FROM public.payment_allocations
       WHERE payment_id = NEW.reversal_of_id AND reversal_of_id IS NULL;
      IF v_alloc_count = 0 THEN
        RAISE EXCEPTION 'Phiếu gốc % chưa có phân bổ thanh toán — không đảo được, kiểm tra lại dữ liệu backfill.',
          v_orig.doc_code;
      END IF;

      FOR v_mirror IN
        SELECT * FROM public.payment_allocations
         WHERE payment_id = NEW.reversal_of_id AND reversal_of_id IS NULL
         ORDER BY payable_id NULLS LAST, receivable_id, id
      LOOP
        IF v_mirror.payable_id IS NOT NULL THEN
          PERFORM 1 FROM public.supplier_payables WHERE id = v_mirror.payable_id FOR NO KEY UPDATE;
        ELSE
          PERFORM 1 FROM public.partner_receivables WHERE id = v_mirror.receivable_id FOR NO KEY UPDATE;
        END IF;

        INSERT INTO public.payment_allocations
          (payment_id, payable_id, receivable_id, settlement_id, settlement_line_id, business_line_id, amount, reversal_of_id)
        VALUES
          (NEW.id, v_mirror.payable_id, v_mirror.receivable_id, v_mirror.settlement_id, v_mirror.settlement_line_id, v_mirror.business_line_id, -v_mirror.amount, v_mirror.id);
        PERFORM public.tvk_recompute_obligation_balance(v_mirror.payable_id, v_mirror.receivable_id);
      END LOOP;
      RETURN NEW;
    END IF;

    IF NEW.payable_id IS NOT NULL THEN
      SELECT amount, amount_paid INTO v_target_amount, v_already_paid
        FROM public.supplier_payables WHERE id = NEW.payable_id FOR NO KEY UPDATE;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Không tìm thấy khoản phải trả %', NEW.payable_id;
      END IF;
      IF v_already_paid + NEW.amount > v_target_amount THEN
        RAISE EXCEPTION 'Thanh toán vượt quá công nợ còn lại của khoản phải trả (còn %, trả %)',
          v_target_amount - v_already_paid, NEW.amount USING ERRCODE = 'P0048';
      END IF;

      v_line_id := public.tvk_resolve_obligation_line(NEW.payable_id, NULL);
      INSERT INTO public.payment_allocations (payment_id, payable_id, business_line_id, amount)
      VALUES (NEW.id, NEW.payable_id, v_line_id, NEW.amount);
      PERFORM public.tvk_recompute_obligation_balance(NEW.payable_id, NULL);
    ELSIF NEW.receivable_id IS NOT NULL THEN
      SELECT amount, amount_paid INTO v_target_amount, v_already_paid
        FROM public.partner_receivables WHERE id = NEW.receivable_id FOR NO KEY UPDATE;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Không tìm thấy khoản phải thu %', NEW.receivable_id;
      END IF;
      IF v_already_paid + NEW.amount > v_target_amount THEN
        RAISE EXCEPTION 'Thu tiền vượt quá công nợ còn lại của khoản phải thu (còn %, thu %)',
          v_target_amount - v_already_paid, NEW.amount USING ERRCODE = 'P0048';
      END IF;

      v_line_id := public.tvk_resolve_obligation_line(NULL, NEW.receivable_id);
      INSERT INTO public.payment_allocations (payment_id, receivable_id, business_line_id, amount)
      VALUES (NEW.id, NEW.receivable_id, v_line_id, NEW.amount);
      PERFORM public.tvk_recompute_obligation_balance(NULL, NEW.receivable_id);
    ELSIF NEW.settlement_id IS NOT NULL THEN
      SELECT * INTO v_settlement FROM public.settlements WHERE id = NEW.settlement_id FOR SHARE;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'Đợt đối soát % không tồn tại.', NEW.settlement_id;
      END IF;

      IF (v_settlement.party_kind = 'SUPPLIER' AND NEW.payment_kind <> 'OUT')
         OR (v_settlement.party_kind = 'PARTNER' AND NEW.payment_kind <> 'IN') THEN
        RAISE EXCEPTION 'Chiều thu/chi không khớp với đợt chốt sổ %.', v_settlement.doc_code;
      END IF;

      IF NEW.amount > v_settlement.total_amount THEN
        RAISE EXCEPTION 'Số tiền phiếu % vượt tổng đợt đối soát % (%).', NEW.doc_code, v_settlement.doc_code, v_settlement.total_amount;
      END IF;

      SELECT ARRAY(SELECT l FROM public.settlement_lines l WHERE l.settlement_id = NEW.settlement_id ORDER BY l.id)
        INTO v_lines;
      IF EXISTS (
        SELECT 1 FROM unnest(v_lines)
         WHERE (v_settlement.party_kind = 'SUPPLIER' AND payable_id IS NULL)
            OR (v_settlement.party_kind = 'PARTNER' AND receivable_id IS NULL)
      ) THEN
        RAISE EXCEPTION 'Đợt chốt sổ % có dòng công nợ sai loại.', v_settlement.doc_code;
      END IF;

      -- Khoá công nợ theo cùng thứ tự với nhánh đảo. Vẫn phân bổ theo
      -- thứ tự dòng chốt sổ để giữ nguyên cách tính của 0028.
      PERFORM 1 FROM public.supplier_payables
       WHERE id IN (SELECT payable_id FROM unnest(v_lines))
       ORDER BY id FOR NO KEY UPDATE;
      PERFORM 1 FROM public.partner_receivables
       WHERE id IN (SELECT receivable_id FROM unnest(v_lines))
       ORDER BY id FOR NO KEY UPDATE;

      FOREACH v_line IN ARRAY v_lines
      LOOP
        IF NEW.amount <= 0 THEN
          EXIT;
        END IF;

        IF v_line.payable_id IS NOT NULL THEN
          SELECT least(NEW.amount, sl.amount - sl.amount_paid) INTO v_alloc
            FROM public.supplier_payables sl WHERE sl.id = v_line.payable_id;
          IF v_alloc > 0 THEN
            v_line_id := public.tvk_resolve_obligation_line(v_line.payable_id, NULL);
            INSERT INTO public.payment_allocations
              (payment_id, payable_id, settlement_id, settlement_line_id, business_line_id, amount)
            VALUES (NEW.id, v_line.payable_id, NEW.settlement_id, v_line.id, v_line_id, v_alloc);
            PERFORM public.tvk_recompute_obligation_balance(v_line.payable_id, NULL);
            NEW.amount := NEW.amount - v_alloc;
          END IF;
        ELSIF v_line.receivable_id IS NOT NULL THEN
          SELECT least(NEW.amount, r.amount - r.amount_paid) INTO v_alloc
            FROM public.partner_receivables r WHERE r.id = v_line.receivable_id;
          IF v_alloc > 0 THEN
            v_line_id := public.tvk_resolve_obligation_line(NULL, v_line.receivable_id);
            INSERT INTO public.payment_allocations
              (payment_id, receivable_id, settlement_id, settlement_line_id, business_line_id, amount)
            VALUES (NEW.id, v_line.receivable_id, NEW.settlement_id, v_line.id, v_line_id, v_alloc);
            PERFORM public.tvk_recompute_obligation_balance(NULL, v_line.receivable_id);
            NEW.amount := NEW.amount - v_alloc;
          END IF;
        END IF;
      END LOOP;

      IF NEW.amount > 0 THEN
        RAISE EXCEPTION 'Phiếu % còn thừa % sau khi phân bổ hết đợt đối soát % — dữ liệu đợt đối soát không khớp.',
          NEW.doc_code, NEW.amount, v_settlement.doc_code;
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

-- 0029: Giữ kiểm tra hoá đơn và ghi sổ quỹ; phiếu đảo chỉ tạo qua RPC.
CREATE OR REPLACE FUNCTION public.reverse_payment(
  p_payment_id uuid,
  p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_payment record;
  v_reversal uuid;
  v_rev_mov_id uuid;
  v_existing uuid;
  v_alloc_count integer;
  v_doc_ids uuid[];
  v_invoice_no text;
  v_role text;
  v_previous_reversal text;
BEGIN
  v_role := public.current_app_role();
  IF v_role IS NULL OR v_role NOT IN ('OWNER', 'ACCOUNTING') THEN
    RAISE EXCEPTION 'Chỉ Chủ cửa hàng và Kế toán mới được đảo bút toán thanh toán.';
  END IF;

  IF p_reason IS NULL OR btrim(p_reason) = '' THEN
    RAISE EXCEPTION 'Đảo bút toán phải ghi rõ lý do.';
  END IF;

  SELECT * INTO v_payment FROM public.payments WHERE id = p_payment_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Phiếu thanh toán % không tồn tại.', p_payment_id;
  END IF;

  IF v_payment.reversal_of_id IS NOT NULL THEN
    RAISE EXCEPTION 'Phiếu % đã là phiếu đảo của phiếu % — không đảo phiếu đảo.',
      v_payment.doc_code, v_payment.reversal_of_id;
  END IF;

  SELECT id INTO v_existing FROM public.payments
   WHERE reversal_of_id = p_payment_id LIMIT 1;
  IF v_existing IS NOT NULL THEN
    RAISE EXCEPTION 'Phiếu % đã bị đảo bởi phiếu % rồi.', v_payment.doc_code, v_existing;
  END IF;

  IF v_payment.amount <= 0 THEN
    RAISE EXCEPTION 'Phiếu % có số tiền % — chỉ đảo phiếu có số tiền dương.',
      v_payment.doc_code, v_payment.amount;
  END IF;

  IF v_payment.payment_kind NOT IN ('IN', 'OUT') THEN
    RAISE EXCEPTION 'Phiếu % có loại % — chỉ đảo phiếu thu/chi thường.',
      v_payment.doc_code, v_payment.payment_kind;
  END IF;

  IF v_payment.payable_id IS NULL
     AND v_payment.receivable_id IS NULL
     AND v_payment.settlement_id IS NULL THEN
    RAISE EXCEPTION 'Phiếu % không gắn công nợ hay đợt đối soát nào — không đảo được.',
      v_payment.doc_code;
  END IF;

  IF v_payment.fund_id IS NULL THEN
    RAISE EXCEPTION 'Phiếu % không gắn quỹ tiền — không đảo được (không biết hoàn tiền về quỹ nào).',
      v_payment.doc_code;
  END IF;

  SELECT count(*) INTO v_alloc_count
    FROM public.payment_allocations WHERE payment_id = p_payment_id;
  IF v_alloc_count = 0 THEN
    RAISE EXCEPTION 'Phiếu % chưa có dòng phân bổ nào — không đảo được.',
      v_payment.doc_code;
  END IF;

  -- (P4b, BL-015) Chặn đảo khi chứng từ gốc đã có hoá đơn GTGT còn
  -- hiệu lực. Phải huỷ bản ghi hoá đơn GTGT trước rồi mới đảo lại.
  -- Phải trả mua hàng (không có sales_document) không bao giờ bị chặn.
  SELECT array_agg(DISTINCT sdl.document_id) INTO v_doc_ids
    FROM public.payment_allocations a
    LEFT JOIN public.partner_receivables r ON r.id = a.receivable_id
    LEFT JOIN public.supplier_payables p ON p.id = a.payable_id
    JOIN public.sales_document_lines sdl
      ON sdl.document_id = coalesce(r.source_document_id, p.source_document_id)
   WHERE a.payment_id = v_payment.id;
  IF v_doc_ids IS NOT NULL THEN
    SELECT vi.invoice_no INTO v_invoice_no
      FROM public.vat_invoice_lines vil
      JOIN public.vat_invoices vi ON vi.id = vil.vat_invoice_id
      JOIN public.sales_document_lines sdl ON sdl.id = vil.sales_document_line_id
     WHERE vil.is_active AND vi.status = 'ISSUED'
       AND sdl.document_id = ANY(v_doc_ids)
     ORDER BY vi.invoice_no LIMIT 1;
    IF v_invoice_no IS NOT NULL THEN
      RAISE EXCEPTION 'Không đảo được: chứng từ gốc đã có hoá đơn GTGT % còn hiệu lực. Huỷ bản ghi hoá đơn trước rồi đảo lại.',
        v_invoice_no;
    END IF;
  END IF;

  -- Phiếu đảo ĐẢO CHIỀU tiền (IN <-> OUT) như 0027: trigger
  -- trg_payments_code cấp mã theo chiều đã đảo (đảo phiếu thu PT
  -- thành phiếu chi PC và ngược lại). Bản 0029 cũ giữ nguyên kind
  -- nên phiếu đảo hiện 2 lần trong lịch sử app (vừa là dòng cùng
  -- kind gốc, vừa được lấy thêm qua reversal_of_id) và cộng trùng
  -- vào tiền đã trả của đợt chốt sổ — đã sửa khi soát doc P4.
  v_previous_reversal := current_setting('tvk.reverse_payment_id', true);
  PERFORM set_config('tvk.reverse_payment_id', p_payment_id::text, true);
  INSERT INTO public.payments
    (payment_kind, amount, payment_date, method, payable_id, receivable_id, settlement_id, fund_id, note, reversal_of_id, created_by)
  VALUES
    (CASE WHEN v_payment.payment_kind = 'IN' THEN 'OUT'::payment_type ELSE 'IN'::payment_type END,
     v_payment.amount, CURRENT_DATE, v_payment.method,
     v_payment.payable_id, v_payment.receivable_id, v_payment.settlement_id, v_payment.fund_id,
     'Đảo của ' || v_payment.doc_code || ': ' || p_reason, v_payment.id, auth.uid())
  RETURNING id INTO v_reversal;
  PERFORM set_config('tvk.reverse_payment_id', coalesce(v_previous_reversal, ''), true);

  -- Đánh dấu dòng tiền gốc đã đảo huỷ (như 0027): sổ quỹ hiện đúng
  -- trạng thái. Dòng tiền đảo (payment_id = v_reversal, kind
  -- REVERSAL) đã được trg_payments_cash_fund tự tạo khi INSERT trên.
  -- Phiếu gốc không gắn quỹ (fund_id NULL) thì UPDATE này khớp 0 dòng.
  SELECT id INTO v_rev_mov_id FROM public.cash_movements WHERE payment_id = v_reversal;
  UPDATE public.cash_movements
     SET is_cancelled = true,
         cancel_reason = 'Đã đảo bút toán ' || v_payment.doc_code || ' (Lý do: ' || trim(p_reason) || ')',
         cancelled_at = now(),
         cancelled_by = auth.uid(),
         reversal_entry_id = v_rev_mov_id
   WHERE payment_id = v_payment.id;

  RETURN v_reversal;
END;
$$;

-- 0035: Chặn tài khoản không có vai trò trước khi xoá phiếu nháp.
CREATE OR REPLACE FUNCTION public.delete_draft_allocation(p_allocation_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_code text;
  v_status text;
  v_deleted integer;
  v_role text;
BEGIN
  v_role := public.current_app_role();
  IF v_role IS NULL OR v_role NOT IN ('OWNER', 'SALES') THEN
    RAISE EXCEPTION 'Chỉ Chủ cửa hàng và Bán hàng mới được xoá phiếu phân bổ nháp.';
  END IF;

  SELECT doc_code, status::text INTO v_code, v_status
    FROM public.allocation_slips
   WHERE id = p_allocation_id
     FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Không tìm thấy phiếu phân bổ.';
  END IF;
  IF v_status <> 'DRAFT' THEN
    RAISE EXCEPTION 'Chỉ xoá được phiếu phân bổ đang ở trạng thái Nháp — phiếu % đã ở trạng thái %.', v_code, v_status;
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.sales_documents WHERE allocation_id = p_allocation_id
  ) THEN
    RAISE EXCEPTION 'Phiếu % đã có chứng từ bán gắn vào — không xoá được.', v_code;
  END IF;

  DELETE FROM public.allocation_lines WHERE allocation_id = p_allocation_id;
  DELETE FROM public.allocation_slips WHERE id = p_allocation_id AND status = 'DRAFT';
  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  IF v_deleted <> 1 THEN
    RAISE EXCEPTION 'Không xoá được phiếu % (phiếu không còn ở trạng thái Nháp hoặc đã bị xoá).', v_code;
  END IF;
END;
$$;

-- 0041: Giữ quy tắc người mua và chuyển công nợ khi xuất hoá đơn.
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
  IF v_role IS NULL OR v_role NOT IN ('OWNER', 'ACCOUNTING') THEN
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

-- Giữ phiếu thu/chi bất biến theo 0027 và kiểm tra dữ liệu phiếu mới.
CREATE OR REPLACE FUNCTION public.tvk_guard_payment_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
BEGIN
  IF NEW.amount <= 0 THEN
    RAISE EXCEPTION 'Số tiền thu/chi phải lớn hơn 0.';
  END IF;
  IF NEW.fund_id IS NULL THEN
    RAISE EXCEPTION 'Phiếu thu/chi phải có quỹ tiền.';
  END IF;

  IF NEW.reversal_of_id IS NOT NULL THEN
    IF current_setting('tvk.reverse_payment_id', true) IS DISTINCT FROM NEW.reversal_of_id::text
       OR current_user IS DISTINCT FROM (
         SELECT pg_get_userbyid(proowner) FROM pg_proc
          WHERE oid = 'public.reverse_payment(uuid,text)'::regprocedure
       ) THEN
      RAISE EXCEPTION 'Chỉ được tạo phiếu đảo bằng chức năng Đảo bút toán.';
    END IF;
    RETURN NEW;
  END IF;

  -- Một phiếu thường gắn với đúng một khoản nợ hoặc một đợt chốt sổ.
  IF num_nonnulls(NEW.receivable_id, NEW.payable_id, NEW.settlement_id) <> 1 THEN
    RAISE EXCEPTION 'Phiếu thu/chi phải gắn với đúng một khoản phải thu, khoản phải trả hoặc đợt chốt sổ.';
  END IF;
  IF (NEW.receivable_id IS NOT NULL AND NEW.payment_kind <> 'IN')
     OR (NEW.payable_id IS NOT NULL AND NEW.payment_kind <> 'OUT') THEN
    RAISE EXCEPTION 'Chiều thu/chi không khớp với loại công nợ.';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_payments_validate_insert ON public.payments;
CREATE TRIGGER trg_payments_validate_insert
BEFORE INSERT ON public.payments
FOR EACH ROW EXECUTE FUNCTION public.tvk_guard_payment_insert();

-- Kiểm tra dữ liệu hiện có khi thêm ràng buộc. Nếu dữ liệu cũ vượt
-- công nợ, giữ dữ liệu và vẫn áp dụng kiểm tra trong trigger.
DO $$
DECLARE
  v_table regclass;
  v_constraint text;
BEGIN
  FOR v_table, v_constraint IN
    VALUES ('public.partner_receivables'::regclass, 'chk_partner_receivables_paid_not_over_amount'),
           ('public.supplier_payables'::regclass, 'chk_supplier_payables_paid_not_over_amount')
  LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = v_table AND conname = v_constraint) THEN
      BEGIN
        EXECUTE format('ALTER TABLE %s ADD CONSTRAINT %I CHECK (amount_paid <= amount)', v_table, v_constraint);
      EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'Bỏ qua ràng buộc trên % vì có khoản đã thu/chi vượt công nợ.', v_table;
      END;
    END IF;
  END LOOP;
END;
$$;

-- Trigger chạy với quyền của câu lệnh ghi. RPC SECURITY DEFINER
-- dùng vai trò sở hữu hàm; yêu cầu trực tiếp qua API dùng vai trò API.
-- Đối số: RPC, trạng thái cũ/mới và các cột RPC cập nhật khi chốt.
CREATE OR REPLACE FUNCTION public.tvk_guard_document_header()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_system_columns text[] := ARRAY['status', 'updated_at'] || TG_ARGV[3:];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status::text = 'DRAFT' THEN
      RETURN NEW;
    END IF;
    IF TG_TABLE_NAME = 'vat_invoices' AND NEW.status::text = 'ISSUED'
       AND current_user = (
         SELECT pg_get_userbyid(proowner) FROM pg_proc
          WHERE oid = 'public.create_vat_invoice(uuid,text,text,date,text,uuid[],uuid)'::regprocedure
       ) THEN
      RETURN NEW;
    END IF;
    RAISE EXCEPTION 'Chứng từ mới phải ở trạng thái nháp hoặc được lập qua chức năng nghiệp vụ.';
  END IF;

  IF TG_OP = 'DELETE' THEN
    IF OLD.status::text = 'DRAFT' THEN
      RETURN OLD;
    END IF;
    RAISE EXCEPTION 'Chỉ được xoá chứng từ nháp.';
  END IF;

  IF OLD.status::text = 'DRAFT' AND NEW.status::text = 'DRAFT' THEN
    RETURN NEW;
  END IF;
  IF OLD.status::text = TG_ARGV[1] AND NEW.status::text = TG_ARGV[2]
     AND current_user = (
       SELECT pg_get_userbyid(proowner) FROM pg_proc WHERE oid = TG_ARGV[0]::regprocedure
     )
     AND to_jsonb(NEW) - v_system_columns = to_jsonb(OLD) - v_system_columns THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Chỉ được sửa chứng từ nháp. Hãy dùng chức năng nghiệp vụ để chuyển trạng thái.';
END;
$$;

-- Đối số: bảng cha và cột khoá ngoại. Khoá cả cha cũ lẫn cha mới
-- để sửa dòng và xác nhận phiếu không đọc hai phiên bản khác nhau.
CREATE OR REPLACE FUNCTION public.tvk_guard_document_line()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_old_id uuid;
  v_new_id uuid;
  v_id uuid;
  v_status text;
BEGIN
  IF TG_OP <> 'INSERT' THEN
    v_old_id := (to_jsonb(OLD) ->> TG_ARGV[1])::uuid;
  END IF;
  IF TG_OP <> 'DELETE' THEN
    v_new_id := (to_jsonb(NEW) ->> TG_ARGV[1])::uuid;
  END IF;

  FOR v_id IN SELECT DISTINCT id FROM unnest(ARRAY[v_old_id, v_new_id]) AS ids(id)
               WHERE id IS NOT NULL ORDER BY id
  LOOP
    EXECUTE format('SELECT status::text FROM %s WHERE id = $1 FOR SHARE', TG_ARGV[0]::regclass)
      INTO v_status USING v_id;

    IF v_status = 'DRAFT' THEN
      CONTINUE;
    END IF;
    -- Khi xoá dây chuyền, header nháp đã qua trigger và đã bị xoá.
    IF TG_OP = 'DELETE' AND v_status IS NULL AND pg_trigger_depth() > 1 THEN
      RETURN OLD;
    END IF;

    IF TG_TABLE_NAME = 'allocation_lines' AND TG_OP = 'UPDATE' AND v_status = 'CONFIRMED' THEN
      IF to_jsonb(NEW) - 'invoice_status' = to_jsonb(OLD) - 'invoice_status'
         AND current_user = (
           SELECT pg_get_userbyid(proowner) FROM pg_proc
            WHERE oid = CASE NEW.invoice_status
              WHEN 'INVOICED' THEN 'public.create_vat_invoice(uuid,text,text,date,text,uuid[],uuid)'::regprocedure
              WHEN 'NOT_INVOICED' THEN 'public.cancel_vat_invoice(uuid)'::regprocedure
            END
         ) THEN
        CONTINUE;
      END IF;
    ELSIF TG_TABLE_NAME = 'vat_invoice_lines' AND v_status = 'ISSUED' THEN
      IF TG_OP = 'INSERT' AND current_user = (
        SELECT pg_get_userbyid(proowner) FROM pg_proc
         WHERE oid = 'public.create_vat_invoice(uuid,text,text,date,text,uuid[],uuid)'::regprocedure
      ) THEN
        CONTINUE;
      END IF;
      IF TG_OP = 'UPDATE' THEN
        IF NOT NEW.is_active
           AND to_jsonb(NEW) - 'is_active' = to_jsonb(OLD) - 'is_active'
           AND current_user = (
             SELECT pg_get_userbyid(proowner) FROM pg_proc
              WHERE oid = 'public.cancel_vat_invoice(uuid)'::regprocedure
           ) THEN
          CONTINUE;
        END IF;
      END IF;
    END IF;

    RAISE EXCEPTION 'Chỉ được thêm, sửa hoặc xoá dòng của chứng từ nháp.';
  END LOOP;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.tvk_guard_payment_insert() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.tvk_guard_document_header() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.tvk_guard_document_line() FROM PUBLIC;

-- Thay trigger 0020 bằng cùng một quy tắc cho các dòng chứng từ.
DROP TRIGGER IF EXISTS trg_tvk_guard_sales_document_lines ON public.sales_document_lines;

DO $$
DECLARE
  v_doc record;
BEGIN
  FOR v_doc IN
    SELECT * FROM (VALUES
      ('purchase_receipts', 'purchase_receipt_items', 'receipt_id', 'confirm_purchase_receipt', 'DRAFT', 'CONFIRMED', ', ''total_amount'', ''total_before_tax'', ''total_vat'''),
      ('consignment_receipts', 'consignment_receipt_items', 'receipt_id', 'confirm_consignment_receipt', 'DRAFT', 'CONFIRMED', ', ''total_amount'''),
      ('sales_documents', 'sales_document_lines', 'document_id', 'confirm_sales_document', 'DRAFT', 'CONFIRMED', ', ''subtotal'', ''total_amount'''),
      ('consignment_out_slips', 'consignment_out_items', 'slip_id', 'confirm_consignment_out', 'DRAFT', 'CONFIRMED', ''),
      ('allocation_slips', 'allocation_lines', 'allocation_id', 'confirm_allocation', 'DRAFT', 'CONFIRMED', ''),
      ('return_documents', 'return_items', 'return_id', 'confirm_return_document', 'DRAFT', 'CONFIRMED', ''),
      ('service_purchases', 'service_purchase_lines', 'purchase_id', 'confirm_service_purchase', 'DRAFT', 'CONFIRMED', ', ''total_amount'', ''total_before_tax'', ''total_vat'''),
      ('vat_invoices', 'vat_invoice_lines', 'vat_invoice_id', 'cancel_vat_invoice', 'ISSUED', 'CANCELLED', '')
    ) AS doc(header_table, line_table, parent_key, rpc, from_status, to_status, system_columns)
  LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS trg_tvk_guard_document_header ON public.%I', v_doc.header_table);
    EXECUTE format(
      'CREATE TRIGGER trg_tvk_guard_document_header BEFORE INSERT OR UPDATE OR DELETE ON public.%I
       FOR EACH ROW EXECUTE FUNCTION public.tvk_guard_document_header(%L, %L, %L%s)',
      v_doc.header_table, 'public.' || v_doc.rpc || '(uuid)', v_doc.from_status, v_doc.to_status, v_doc.system_columns
    );

    EXECUTE format('DROP TRIGGER IF EXISTS trg_tvk_guard_document_line ON public.%I', v_doc.line_table);
    EXECUTE format(
      'CREATE TRIGGER trg_tvk_guard_document_line BEFORE INSERT OR UPDATE OR DELETE ON public.%I
       FOR EACH ROW EXECUTE FUNCTION public.tvk_guard_document_line(%L, %L)',
      v_doc.line_table, 'public.' || v_doc.header_table, v_doc.parent_key
    );
  END LOOP;
END;
$$;

-- Kiểm chứng trigger đang hoạt động trên tất cả các bảng cần khoá.
DO $$
DECLARE
  v_table regclass;
  v_trigger text;
BEGIN
  FOR v_table, v_trigger IN
    SELECT unnest(ARRAY['public.purchase_receipts', 'public.consignment_receipts', 'public.sales_documents', 'public.consignment_out_slips',
                        'public.allocation_slips', 'public.return_documents', 'public.service_purchases', 'public.vat_invoices']::regclass[]),
           'trg_tvk_guard_document_header'
    UNION ALL
    SELECT unnest(ARRAY['public.purchase_receipt_items', 'public.consignment_receipt_items', 'public.sales_document_lines', 'public.consignment_out_items',
                        'public.allocation_lines', 'public.return_items', 'public.service_purchase_lines', 'public.vat_invoice_lines']::regclass[]),
           'trg_tvk_guard_document_line'
    UNION ALL
    VALUES ('public.payments'::regclass, 'trg_payments_validate_insert'),
           ('public.payments'::regclass, 'trg_payments_apply'),
           ('public.payments'::regclass, 'trg_payments_no_mutation')
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_trigger WHERE tgrelid = v_table AND tgname = v_trigger AND tgenabled IN ('O', 'A')
    ) THEN
      RAISE EXCEPTION '0048: thiếu trigger % trên bảng %.', v_trigger, v_table;
    END IF;
  END LOOP;
END;
$$;

-- Ràng buộc có thể vắng mặt khi migration gặp dữ liệu cũ vượt số dư.
DO $$
DECLARE
  v_table regclass;
  v_constraint text;
  v_has_overpayment boolean;
BEGIN
  FOR v_table, v_constraint IN
    VALUES ('public.partner_receivables'::regclass, 'chk_partner_receivables_paid_not_over_amount'),
           ('public.supplier_payables'::regclass, 'chk_supplier_payables_paid_not_over_amount')
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE amount_paid > amount)', v_table)
       INTO v_has_overpayment;
    IF NOT v_has_overpayment AND NOT EXISTS (
      SELECT 1 FROM pg_constraint WHERE conrelid = v_table AND conname = v_constraint AND convalidated
    ) THEN
      RAISE EXCEPTION '0048: thiếu ràng buộc số dư trên bảng %.', v_table;
    END IF;
  END LOOP;
END;
$$;

COMMIT;
