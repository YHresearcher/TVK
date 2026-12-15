import DateInput from "@/components/DateInput";
import SubmitButton from "@/components/SubmitButton";
import { btnGhostCls, inputCls } from "@/components/ui";
import { updateDebtTermsAction } from "@/lib/actions";
import type { AnyRow } from "@/lib/types";
import { formatDate } from "@/lib/format";

export default function DebtTerms({ debt, kind, editable }: {
  debt: AnyRow;
  kind: "RECEIVABLE" | "PAYABLE";
  editable: boolean;
}) {
  return (
    <>
      {debt.terms_changed_at && (
        <p className="text-xs text-sand-muted">
          Cập nhật {formatDate(debt.terms_changed_at)}
          {debt.previous_due_date && <> · Hạn trước {formatDate(debt.previous_due_date)}</>}
        </p>
      )}
      {debt.note && <p className="max-w-48 whitespace-pre-wrap text-xs text-sand-muted">{debt.note}</p>}
      {editable && (
        <details className="mt-1">
          <summary className="cursor-pointer text-xs text-blue-700">Sửa hạn hoặc ghi chú</summary>
          <form action={updateDebtTermsAction} className="mt-2 min-w-40 space-y-2">
            <input type="hidden" name="id" value={debt.id} />
            <input type="hidden" name="kind" value={kind} />
            <DateInput ariaLabel="Hạn thanh toán" name="due_date" defaultValue={debt.due_date ?? undefined} className={inputCls} />
            <textarea name="note" aria-label="Ghi chú" defaultValue={debt.note ?? ""} rows={2} className={inputCls} />
            <SubmitButton className={btnGhostCls}>Lưu</SubmitButton>
          </form>
        </details>
      )}
    </>
  );
}
