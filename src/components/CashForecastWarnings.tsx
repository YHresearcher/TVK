import { formatVND } from "@/lib/format";
import type { CashFlowRunway } from "@/lib/audit";

export default function CashForecastWarnings({ cashflow }: { cashflow: CashFlowRunway }) {
  if (!cashflow.configured) return null;
  const { overduePayables, overdueReceivables, fixedBudgetConfigured } = cashflow;
  const hasOverdue = overduePayables > 0 || overdueReceivables > 0;
  if (!hasOverdue && fixedBudgetConfigured) return null;

  return (
    <div role="alert" className="mt-3 space-y-1 rounded-lg border border-amber-300 bg-amber-50 px-3 py-2 text-sm text-amber-950">
      {hasOverdue && (
        <>
          <p>Phải trả nhà cung cấp quá hạn <strong>{formatVND(overduePayables)}</strong></p>
          <p>Phải thu quá hạn <strong>{formatVND(overdueReceivables)}</strong></p>
          <p className="text-xs">Các khoản quá hạn nằm ngoài dự báo theo lịch.</p>
        </>
      )}
      {!fixedBudgetConfigured && <p><strong>Chưa có ngân sách chi cố định.</strong> Số dư dự báo chưa tính khoản này.</p>}
    </div>
  );
}
