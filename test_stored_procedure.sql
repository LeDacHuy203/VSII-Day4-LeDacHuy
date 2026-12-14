-- ============================================================================
-- BƯỚC 5: SCRIPT KIỂM THỬ & ĐO EXECUTION PLAN (CHẠY TRÊN DB [transaction_limit_db])
-- Tách riêng khỏi stored_procedure.sql để tránh chạy nhầm giao dịch khi deploy.
-- ============================================================================

-- 1. Kiểm thử SP1: Check Thời hạn Giao dịch
CALL limit_mgmt.sp_check_thoi_han_giao_dich('CIF000001', DATE '2026-12-14', NULL, NULL, NULL); -- PASS
CALL limit_mgmt.sp_check_thoi_han_giao_dich('CIF000003', DATE '2026-12-14', NULL, NULL, NULL); -- FAIL (hết hạn 2026-11-30)
CALL limit_mgmt.sp_check_thoi_han_giao_dich('CIF000005', DATE '2026-12-14', NULL, NULL, NULL); -- PASS (giá trị biên đúng ngày)

-- 2. Kiểm thử SP2: Check Hạn mức Giao dịch
CALL limit_mgmt.sp_check_han_muc_giao_dich('CIF000001', 30000000.00, NULL, NULL, NULL); -- PASS (60M + 30M <= 100M)
CALL limit_mgmt.sp_check_han_muc_giao_dich('CIF000001', 50000000.00, NULL, NULL, NULL); -- FAIL (60M + 50M > 100M)
CALL limit_mgmt.sp_check_han_muc_giao_dich('CIF000004',        1.00, NULL, NULL, NULL); -- FAIL (đã chạm trần 100M)

-- 3. Kiểm thử SP3: Tổng hợp Tạo Lệnh / Hủy Lệnh (tất cả 4 tổ hợp + Duplicate)
-- TH1 (Pass, Pass) => YES, TAO_LENH (CIF000001: TGD 60M -> 90M)
CALL limit_mgmt.sp_xu_ly_dat_lenh('ORD-2026-0011', 'CIF000001', 30000000.00, DATE '2026-12-14', NULL, NULL, NULL, NULL);

-- TH1 Giá trị biên (Pass, Pass) => YES, TAO_LENH (CIF000005: đúng ngày 14/12, đúng chạm trần 200M)
CALL limit_mgmt.sp_xu_ly_dat_lenh('ORD-2026-0012', 'CIF000005', 20000000.00, DATE '2026-12-14', NULL, NULL, NULL, NULL);

-- TH2 (Pass Thời hạn, Fail Hạn mức) => NO, HUY_LENH (CIF000004 dư 0)
CALL limit_mgmt.sp_xu_ly_dat_lenh('ORD-2026-0013', 'CIF000004', 1000000.00, DATE '2026-12-14', NULL, NULL, NULL, NULL);

-- TH2 (Fail Thời hạn, Pass Hạn mức) => NO, HUY_LENH (CIF000003 hết hạn 30/11, dư 30M)
CALL limit_mgmt.sp_xu_ly_dat_lenh('ORD-2026-0014', 'CIF000003', 10000000.00, DATE '2026-12-14', NULL, NULL, NULL, NULL);

-- TH2 (Fail Thời hạn, Fail Hạn mức) => NO, HUY_LENH (CIF000003 hết hạn + vượt 50M)
CALL limit_mgmt.sp_xu_ly_dat_lenh('ORD-2026-0015', 'CIF000003', 40000000.00, DATE '2026-12-14', NULL, NULL, NULL, NULL);

-- Edge Case: Trùng mã lệnh ORD-2026-0011 (Idempotency) => NO, HUY_LENH (TGD không bị cộng đúp)
CALL limit_mgmt.sp_xu_ly_dat_lenh('ORD-2026-0011', 'CIF000001', 1000000.00, DATE '2026-12-14', NULL, NULL, NULL, NULL);

-- 4. Kiểm tra Execution Plan: Xác nhận Covering Index dùng Index-Only Scan
EXPLAIN (ANALYZE, BUFFERS)
SELECT SUM(gia_tri_giao_dich)
FROM limit_mgmt.lenh
WHERE cif = 'CIF000001'
  AND ngay_dat_lenh >= DATE '2026-12-01';

-- 5. Kiểm tra đối soát tổng cuối cùng (chenh_lech phải luôn = 0.00)
SELECT kh.cif,
       dm.gia_tri                                     AS hmgd,
       kh.tgd                                         AS tgd_luu_tru,
       COALESCE(SUM(l.gia_tri_giao_dich), 0.00)       AS tong_lenh_thuc_te,
       kh.tgd - COALESCE(SUM(l.gia_tri_giao_dich), 0) AS chenh_lech
FROM limit_mgmt.khach_hang kh
         INNER JOIN limit_mgmt.danh_muc_hmgd dm ON dm.id = kh.danh_muc_hmgd_id
         LEFT JOIN limit_mgmt.lenh l ON l.cif = kh.cif
GROUP BY kh.cif, dm.gia_tri, kh.tgd
ORDER BY kh.cif;
