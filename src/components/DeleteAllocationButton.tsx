"use client";

import { btnGhostCls } from "@/components/ui";
import SubmitButton from "@/components/SubmitButton";

/** Nút xoá phiếu phân bổ NHÁP — chỉ hiện khi phiếu còn DRAFT (quyền kiểm tra lại phía server). */
export default function DeleteAllocationButton({
  allocationId,
  docCode,
  action,
}: {
  allocationId: string;
  docCode: string;
  action: (formData: FormData) => Promise<void>;
}) {
  return (
    <form
      action={action}
      onSubmit={(e) => {
        if (
          !window.confirm(
            `Xoá hẳn phiếu phân bổ nháp ${docCode}? Phiếu và các dòng chia của nó sẽ biến mất. Chỉ xoá được phiếu chưa xác nhận — thao tác này không khôi phục được.`
          )
        )
          e.preventDefault();
      }}
    >
      <input type="hidden" name="id" value={allocationId} />
      <SubmitButton className={btnGhostCls}>Xoá phiếu nháp</SubmitButton>
    </form>
  );
}
