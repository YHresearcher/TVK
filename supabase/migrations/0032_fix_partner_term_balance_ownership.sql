-- 0032_fix_partner_term_balance_ownership.sql
-- ---------------------------------------------------------------------
-- LỖI GỐC (phát hiện 02/12/2026 khi xác nhận PB-2612-0001, 223.700.000đ):
-- Nhớt là hàng TVK đã MUA ĐỨT (lô OWNED), chỉ gửi nhờ kho đối tác
-- Apeiron giữ hộ vì TVK không có kho trữ hàng cồng kềnh. Nhưng phiếu
-- gửi kho GK-2611-0001 ghi điều khoản CONSIGNMENT (mặc định của form),
-- và view v_partner_term_balance suy ra "bản chất" phân bổ từ điều
-- khoản gửi kho đó (term = 'PURCHASE' -> PURCHASED, còn lại ->
-- CONSIGNED). Kết quả: toàn bộ nhớt ở Apeiron bị tính là CONSIGNED,
-- hạn mức PURCHASED còn lại = 0 (thực tế là không có hàng nào), nên
-- confirm_allocation() chặn ở khoá 2 ("Phân bổ vượt hạn mức
-- PURCHASED") dù kho đối tác đủ hàng và phiếu phân bổ ghi đúng nguồn
-- mua đứt. Bấm xác nhận lại cũng lỗi y như cũ vì hàm chặn trước khi
-- đổi trạng thái.
-- SỬA (chỉ đổi cách suy ra bản chất trong view, giữ nguyên mọi thứ
-- còn lại): bản chất phân bổ phải theo QUYỀN SỞ HỮU THẬT của lô hàng
-- (stock_batches.ownership) — lô OWNED -> PURCHASED, lô CONSIGNED ->
-- CONSIGNED — không phụ thuộc điều khoản ghi trên phiếu gửi kho.
-- Điều này khớp SPEC 8.4: phân bổ chốt "nguồn mua đứt hay ký gửi"
-- của hàng hoá, và chứng từ BH (mua đứt) / KG (ký gửi) sinh theo đó;
-- lô ký gửi nhận từ NCC vẫn sinh phải trả NCC gốc như cũ khi bán.
-- KHÔNG ĐỔI: điều khoản gửi kho (consignment_out_items.term), hạn
-- mức ký gửi trong confirm_consignment_out() (vẫn tính theo term),
-- confirm_allocation() và mọi hàm khác, tên/cột/vị trí cột của view
-- (giữ đúng 6 cột cũ theo đúng thứ tự để CREATE OR REPLACE không
-- lỗi 42P16), và quyền xem view (security_invoker + grant được
-- ghi lại rõ ràng bên dưới).
-- LƯU Ý RỦI RO: nếu từng có phiếu GK ghi term PURCHASE cho lô
-- CONSIGNED (hàng ký gửi của NCC gửi tiếp cho đối tác), hạn mức
-- của các lô đó sẽ chuyển từ PURCHASED sang CONSIGNED. Trước khi
-- chạy live, kiểm tra bằng câu truy vấn ở cuối file (phần chú
-- thích): nếu có hàng nào như vậy thì DỪNG và đánh giá lại, đừng
-- chạy migration này.
-- ---------------------------------------------------------------------
BEGIN;

create or replace view public.v_partner_term_balance as
with delivered as (
  select s.partner_id, b.product_id,
         case when b.ownership = 'OWNED' then 'PURCHASED' else 'CONSIGNED' end as nature,
         sum(i.qty) as qty_delivered
  from consignment_out_items i
  join consignment_out_slips s on s.id = i.slip_id and s.status = 'CONFIRMED'
  join stock_batches b on b.id = i.batch_id
  group by s.partner_id, b.product_id, nature
),
allocated as (
  select a.partner_id, al.product_id, al.nature::text as nature, sum(al.qty) as qty_allocated
  from allocation_lines al
  join allocation_slips a on a.id = al.allocation_id and a.status = 'CONFIRMED'
  group by a.partner_id, al.product_id, al.nature
)
select d.partner_id, d.product_id, d.nature,
       d.qty_delivered,
       coalesce(a.qty_allocated, 0) as qty_allocated,
       d.qty_delivered - coalesce(a.qty_allocated, 0) as qty_remaining_allocatable
from delivered d
left join allocated a
  on a.partner_id = d.partner_id and a.product_id = d.product_id and a.nature = d.nature;

alter view public.v_partner_term_balance set (security_invoker = true);
grant select on public.v_partner_term_balance to authenticated;

COMMIT;

-- ---------------------------------------------------------------------
-- KIỂM TRA TRƯỚC KHI CHẠY LIVE (chỉ đọc, chạy trong SQL Editor):
-- 1) GK-2611-0001 ghi term gì cho từng lô (kỳ vọng: CONSIGNMENT cho
--    các lô OWNED — đúng nguyên nhân lỗi):
--    select i.term, b.ownership, b.batch_code, i.qty
--      from consignment_out_items i
--      join consignment_out_slips s on s.id = i.slip_id
--      join stock_batches b on b.id = i.batch_id
--     where s.doc_code = 'GK-2611-0001';
-- 2) Có lô CONSIGNED nào từng được gửi với term PURCHASE không
--    (nếu có hàng nào trả về thì DỪNG, đừng chạy migration này):
--    select s.doc_code, b.batch_code, b.ownership, i.term, i.qty
--      from consignment_out_items i
--      join consignment_out_slips s on s.id = i.slip_id
--      join stock_batches b on b.id = i.batch_id
--     where b.ownership = 'CONSIGNED' and i.term = 'PURCHASE';
-- 3) Sau khi chạy, hạn mức PURCHASED ở Apeiron cho 3 mặt hàng nhớt
--    200L phải đủ: 20W50 >= 9, 15W40 >= 2, Hydraulic 68 >= 5:
--    select product_id, nature, qty_delivered, qty_allocated,
--           qty_remaining_allocatable
--      from v_partner_term_balance
--     where partner_id = (select id from partners where name ilike '%Apeiron%')
--       and nature = 'PURCHASED';
-- ---------------------------------------------------------------------
