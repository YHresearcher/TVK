-- 0035_delete_draft_allocation.sql
-- ---------------------------------------------------------------------
-- LỖI GỐC (phát hiện 02/12/2026 khi xoá phiếu nháp PB-2612-0001):
-- Người dùng bấm "Xoá phiếu nháp", app báo "Đã lưu thành công." và
-- chuyển về /partner-consumption?ok=1, nhưng phiếu vẫn còn đó — chỉ
-- các dòng của nó bị xoá, còn lại vỏ rỗng ("Chưa có dòng nào.").
-- NGUYÊN NHÂN: migration 0003 sinh policy RLS theo bảng — dòng
-- allocation_lines có del=true (có policy DELETE cho OWNER/SALES/
-- ACCOUNTING) nhưng phiếu allocation_slips có del=false (KHÔNG có
-- policy DELETE nào, đúng thiết kế fail-closed: phiếu đầu chỉ xoá
-- qua hàm SECURITY DEFINER, như delete_receipt). PostgREST khi DELETE
-- một dòng không khớp policy DELETE nào thì KHÔNG trả lỗi — nó trả
-- thành công với 0 dòng bị ảnh hưởng (RLS lọc lặng lẽ). Action
-- deleteDraftAllocationAction (0033) chỉ kiểm tra slipError mà
-- không kiểm tra số dòng thực sự bị xoá, nên nó redirect ?ok=1
-- trong khi phiếu vẫn còn nguyên.
-- SỬA (theo đúng mẫu delete_receipt, migration 0012):
-- Hàm SECURITY DEFINER delete_draft_allocation(p_allocation_id):
-- kiểm tra quyền NGAY TRONG HÀM (vì security definer bỏ qua RLS),
-- khoá phiếu, chỉ cho xoá khi DRAFT và chưa có chứng từ bán gắn vào,
-- xoá dòng rồi xoá phiếu trong cùng một transaction, và KIỂM TRA
-- số dòng phiếu thực sự bị xoá (GET DIAGNOSTICS) — nếu bằng 0 thì
-- raise lỗi thay vì báo thành công. Action đổi sang gọi RPC này,
-- không xoá trực tiếp qua PostgREST nữa.
-- KHÔNG ĐỔI: điều kiện được xoá (chỉ DRAFT, chưa có chứng từ bán),
-- quyền gọi (OWNER/SALES), mã phiếu không tái sử dụng.
-- ---------------------------------------------------------------------
BEGIN;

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
BEGIN
  IF public.current_app_role() NOT IN ('OWNER', 'SALES') THEN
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

REVOKE ALL ON FUNCTION public.delete_draft_allocation(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_draft_allocation(uuid) TO authenticated;

-- ---------------------------------------------------------------------
-- Kiểm chứng cuối migration.
-- ---------------------------------------------------------------------
DO $$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count FROM pg_proc
   WHERE proname = 'delete_draft_allocation' AND pronargs = 1;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'POST-CHECK FAIL: delete_draft_allocation không đúng 1 bản, đang có %.', v_count;
  END IF;
  RAISE NOTICE 'POST-CHECK | 0035 OK | delete_draft_allocation 1 ban, SECURITY DEFINER';
END $$;

COMMIT;

-- ---------------------------------------------------------------------
-- KIỂM TRA TRƯỚC KHI CHẠY LIVE (chỉ đọc, chạy trong SQL Editor):
-- Hàm chưa có (kỳ vọng: 0 dòng):
--    select proname from pg_proc where proname = 'delete_draft_allocation';
-- SAU KHI CHẠY: hàm có 1 bản; phiếu PB-2612-0001 vẫn còn vỏ rỗng
-- (DRAFT, 0 dòng) cho tới khi người dùng bấm lại "Xoá phiếu nháp"
-- trong app — lần này RPC sẽ xoá hẳn phiếu.
-- ---------------------------------------------------------------------
