-- ============================================================================
-- BƯỚC 5: SCRIPT KIỂM THỬ & ĐO EXECUTION PLAN (CHẠY TRÊN DB [transaction_limit_db])
-- Tách riêng khỏi stored_procedure.sql để tránh chạy nhầm giao dịch khi deploy.
-- ============================================================================

-- 1. Kiểm thử SP1: Check Thời hạn Giao dịch
CALL check_thoi_han('CIF001','2026-12-15',NULL,NULL);--PASS (Còn hạn)
CALL check_thoi_han('CIF001','2027-01-01',NULL,NULL);--FAIL (Hết hạn)
CALL check_thoi_han('CIF002','2026-06-30',NULL,NULL);--PASS (Còn hạn)
CALL check_thoi_han('CIF003','2026-07-01',NULL,NULL);--FAIL (Không tìm thấy khách hàng)

-- 2. Kiểm thử SP2: Check Hạn mức Giao dịch
CALL check_han_muc('CIF001',20000000,NULL,NULL); --PASS (CIF001: TGD 50M + 20M = 70M < 100M)
CALL check_han_muc('CIF001',60000000,NULL,NULL); --FAIL (CIF001: TGD 50M + 60M = 110M > 100M)
CALL check_han_muc('CIF002',40000000,NULL,NULL); --PASS (CIF002: TGD 45M + 40M = 85M < 50M)

-- 3. Kiểm thử SP3: Tổng hợp Tạo Lệnh / Hủy Lệnh (tất cả 4 tổ hợp + Duplicate)
CALL tao_lenh_giao_dich('LENH001','CIF001',20000000,'2026-12-15',NULL,NULL); --PASS (CIF001: TGD 50M + 20M = 70M < 100M, còn hạn)
CALL tao_lenh_giao_dich('LENH002','CIF001',60000000,'2026-12-15',NULL,NULL); --FAIL (CIF001: TGD 50M + 60M = 110M > 100M, còn hạn)
CALL tao_lenh_giao_dich('LENH003','CIF001',20000000,'2027-01-01',NULL,NULL); --FAIL (CIF001: TGD 50M + 20M = 70M < 100M, hết hạn)
CALL tao_lenh_giao_dich('LENH004','CIF002',40000000,'2026-06-30',NULL,NULL); --PASS (CIF002: TGD 45M + 40M = 85M < 50M, còn hạn)

UPDATE khach_hang
SET tgd = 50000000
WHERE cif = 'CIF001';

UPDATE khach_hang
SET tgd = 45000000
WHERE cif = 'CIF002';