-- 0037_monthly_fixed_costs.sql
-- ---------------------------------------------------------------------
-- VẤN ĐỀ (yêu cầu 03/12/2026): công ty có chi phí cố định 21.740.000đ
-- mỗi tháng (lương nhân công 10.740.000 + lương tạp vụ 3.000.000 +
-- thuê nhà 8.000.000) nhưng app chỉ có ghi tay từng khoản chi vận
-- hành — mỗi tháng phải nhập lại 3 lần, dễ sót, dễ ghi trùng.
--
-- GIẢI PHÁP: RPC record_monthly_fixed_costs(fund, ngày) ghi 1 lần tất
-- cả khoản mục chi CỐ ĐỊNH (is_fixed, ngân sách tháng > 0, đang bật)
-- của tháng chứa ngày đó. Khoản nào đã có bút toán OPERATING trong
-- tháng thì BỎ QUA (không ghi trùng); khoản nào chưa có thì ghi mới.
-- Ghi theo đúng cơ chế của record_operating_cash_movement (0027):
-- SECURITY DEFINER, chỉ OWNER, số tiền âm với khoản chi, diễn giải
-- "Chi cố định tháng MM/YYYY: <tên khoản mục>".
--
-- SAU KHI CHẠY: đặt ngân sách cho CHI_LUONG = 10.740.000,
-- CHI_MAT_BANG = 8.000.000 và thêm khoản mục CHI_LUONG_TAP_VU =
-- 3.000.000 (xem ghi chú cuối file). Nút "Ghi chi phí cố định tháng
-- này" ở trang Sổ quỹ & Dòng tiền sẽ ghi 3 bút toán/tháng.
-- ---------------------------------------------------------------------

BEGIN;

CREATE OR REPLACE FUNCTION public.record_monthly_fixed_costs(
  p_fund_id uuid,
  p_movement_date date
) RETURNS TABLE (
  category_code text,
  category_name text,
  amount numeric(15,2),
  movement_id uuid,
  status text
)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_fund record;
  v_month_start date;
  v_month_end date;
  v_cat record;
  v_id uuid;
  v_any boolean := false;
BEGIN
  IF current_app_role() IS NULL OR current_app_role() <> 'OWNER' THEN
    RAISE EXCEPTION 'Chỉ Chủ cửa hàng mới được ghi nhận chi phí cố định.';
  END IF;

  SELECT id, is_active INTO v_fund FROM public.cash_funds WHERE id = p_fund_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Không tìm thấy quỹ tiền.';
  END IF;
  IF NOT v_fund.is_active THEN
    RAISE EXCEPTION 'Quỹ tiền đã chọn đang tắt.';
  END IF;

  v_month_start := date_trunc('month', coalesce(p_movement_date, current_date))::date;
  v_month_end := (v_month_start + interval '1 month')::date;

  FOR v_cat IN
    SELECT id, code, name, monthly_budget
    FROM public.cash_categories
    WHERE kind = 'OUT' AND is_fixed AND is_active AND monthly_budget > 0
    ORDER BY code
  LOOP
    v_any := true;

    -- Khoản này đã có bút toán chi vận hành trong tháng thì bỏ qua.
    IF EXISTS (
      SELECT 1 FROM public.cash_movements
      WHERE category_id = v_cat.id
        AND movement_kind = 'OPERATING'
        AND NOT is_cancelled
        AND movement_date >= v_month_start
        AND movement_date < v_month_end
    ) THEN
      category_code := v_cat.code;
      category_name := v_cat.name;
      amount := v_cat.monthly_budget;
      movement_id := NULL;
      status := 'SKIPPED';
      RETURN NEXT;
      CONTINUE;
    END IF;

    INSERT INTO public.cash_movements
      (fund_id, movement_kind, category_id, amount, movement_date, note, created_by)
    VALUES
      (p_fund_id, 'OPERATING', v_cat.id,
       -v_cat.monthly_budget,
       coalesce(p_movement_date, current_date),
       'Chi cố định tháng ' || to_char(v_month_start, 'MM/YYYY') || ': ' || v_cat.name,
       auth.uid())
    RETURNING id INTO v_id;

    category_code := v_cat.code;
    category_name := v_cat.name;
    amount := v_cat.monthly_budget;
    movement_id := v_id;
    status := 'CREATED';
    RETURN NEXT;
  END LOOP;

  IF NOT v_any THEN
    RAISE EXCEPTION 'Chưa có khoản mục chi cố định nào có ngân sách tháng lớn hơn 0. Vào Cài đặt khoản mục để đặt ngân sách trước.';
  END IF;

  RETURN;
END $$;

REVOKE ALL ON FUNCTION public.record_monthly_fixed_costs(uuid, date) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.record_monthly_fixed_costs(uuid, date) TO authenticated;

COMMIT;

-- GHI CHÚ TRIỂN KHAI (chạy tay sau khi áp migration, KHÔNG nằm trong
-- transaction trên): đặt ngân sách 3 khoản cố định tháng 12/2026:
--   UPDATE public.cash_categories SET monthly_budget = 10740000
--     WHERE code = 'CHI_LUONG';
--   UPDATE public.cash_categories SET monthly_budget = 8000000
--     WHERE code = 'CHI_MAT_BANG';
--   INSERT INTO public.cash_categories
--     (code, name, kind, group_key, is_fixed, monthly_budget, is_active, is_system)
--   VALUES ('CHI_LUONG_TAP_VU', 'Lương tạp vụ', 'OUT', 'SALARY',
--           true, 3000000, true, false);
-- Tổng 21.740.000đ/tháng. Runway (audit.ts) tự lấy tổng này thay cho
-- mặc định 30.000.000đ cũ.
