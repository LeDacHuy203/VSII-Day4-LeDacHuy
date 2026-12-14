-- ============================================================================
-- BƯỚC 3: SEED DỮ LIỆU MẪU (IDEMPOTENT - CHẠY TRÊN DB [transaction_limit_db])
-- Đặc điểm:
--   - Chỉ chèn khi bảng danh_muc_hmgd đang trống (chạy lại nhiều lần không lỗi)
--   - Khớp 100% đối soát giữa `khach_hang.tgd` và `SUM(lenh.gia_tri_giao_dich)`
-- ============================================================================

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM limit_mgmt.danh_muc_hmgd) THEN
        -- 1. Danh mục HMGD (5 gói hạn mức)
        INSERT INTO limit_mgmt.danh_muc_hmgd (gia_tri, thoi_han)
        VALUES (100000000.00, DATE '2026-12-31'), -- ID = 1: Gói Chuẩn (100M, còn hạn đến 31/12/2026)
               (500000000.00, DATE '2027-06-30'), -- ID = 2: Gói VIP (500M, còn hạn dài)
               ( 50000000.00, DATE '2026-11-30'), -- ID = 3: Gói Đã Hết Hạn (50M, hết hạn 30/11/2026)
               (200000000.00, DATE '2026-12-14'), -- ID = 4: Gói Biên Thời Hạn (200M, hết hạn đúng 14/12/2026)
               ( 30000000.00, DATE '2026-10-01'); -- ID = 5: Gói Cơ Bản Đã Hết Hạn (30M)

        -- 2. Khách hàng (6 khách hàng phủ mọi kịch bản)
        INSERT INTO limit_mgmt.khach_hang (ma_khach_hang, cif, tgd, danh_muc_hmgd_id)
        VALUES ('KH001', 'CIF000001',  60000000.00, 1), -- Còn hạn, HMGD 100M, dư 40M
               ('KH002', 'CIF000002', 150000000.00, 2), -- VIP còn hạn dài, HMGD 500M, dư 350M
               ('KH003', 'CIF000003',  20000000.00, 3), -- HẾT HẠN (30/11/2026), HMGD 50M, dư 30M
               ('KH004', 'CIF000004', 100000000.00, 1), -- Còn hạn, đã chạm trần 100M/100M (dư 0)
               ('KH005', 'CIF000005', 180000000.00, 4), -- Biên thời hạn 14/12/2026, HMGD 200M, dư 20M
               ('KH006', 'CIF000006',         0.00, 1); -- Khách hàng mới (TGD = 0)

        -- 3. Lệnh lịch sử (10 lệnh, tổng từng CIF khớp chính xác TGD)
        INSERT INTO limit_mgmt.lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh)
        VALUES ('ORD-2026-0001', 'CIF000001',  25000000.00, DATE '2026-12-01'),
               ('ORD-2026-0002', 'CIF000001',  35000000.00, DATE '2026-12-08'),
               ('ORD-2026-0003', 'CIF000002', 100000000.00, DATE '2026-12-02'),
               ('ORD-2026-0004', 'CIF000002',  50000000.00, DATE '2026-12-10'),
               ('ORD-2026-0005', 'CIF000003',  12000000.00, DATE '2026-11-10'),
               ('ORD-2026-0006', 'CIF000003',   8000000.00, DATE '2026-11-25'),
               ('ORD-2026-0007', 'CIF000004',  60000000.00, DATE '2026-12-03'),
               ('ORD-2026-0008', 'CIF000004',  40000000.00, DATE '2026-12-11'),
               ('ORD-2026-0009', 'CIF000005', 100000000.00, DATE '2026-12-05'),
               ('ORD-2026-0010', 'CIF000005',  80000000.00, DATE '2026-12-12');

        -- Cập nhật thống kê cho Query Planner ngay sau khi nạp dữ liệu
        RAISE NOTICE 'Seed dữ liệu mẫu thành công.';
    ELSE
        RAISE NOTICE 'Dữ liệu mẫu đã tồn tại, bỏ qua bước INSERT.';
    END IF;
END $$;

ANALYZE limit_mgmt.danh_muc_hmgd;
ANALYZE limit_mgmt.khach_hang;
ANALYZE limit_mgmt.lenh;

-- Kiểm tra đối soát ngay sau khi seed (cột chenh_lech phải = 0.00 ở mọi dòng)
SELECT kh.cif,
       kh.ma_khach_hang,
       dm.gia_tri                                     AS hmgd,
       dm.thoi_han,
       kh.tgd                                         AS tgd_luu_tru,
       COALESCE(SUM(l.gia_tri_giao_dich), 0.00)       AS tong_lenh_thuc_te,
       kh.tgd - COALESCE(SUM(l.gia_tri_giao_dich), 0) AS chenh_lech,
       dm.gia_tri - kh.tgd                            AS han_muc_con_lai
FROM limit_mgmt.khach_hang kh
         INNER JOIN limit_mgmt.danh_muc_hmgd dm ON dm.id = kh.danh_muc_hmgd_id
         LEFT JOIN limit_mgmt.lenh l ON l.cif = kh.cif
GROUP BY kh.cif, kh.ma_khach_hang, dm.gia_tri, dm.thoi_han, kh.tgd
ORDER BY kh.cif;
