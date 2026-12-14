-- ============================================================================
-- BƯỚC 2: TẠO SCHEMA, 3 BẢNG & INDEX TỐI ƯU (CHẠY TRÊN DB [transaction_limit_db])
-- Tối ưu áp dụng:
--   1. Column Alignment (8-byte -> 4-byte -> variable-length) giảm padding byte
--   2. fillfactor = 80 + autovacuum tuning cho `khach_hang` để tối ưu HOT Update
--   3. Covering Index (INCLUDE) trên `lenh` giúp Index-Only Scan khi đối soát TGD
--   4. Ràng buộc CHECK chặt chống chuỗi rỗng/khoảng trắng và số tiền âm
-- ============================================================================

-- 1. Tạo schema riêng `limit_mgmt`
CREATE SCHEMA IF NOT EXISTS limit_mgmt;

COMMENT ON SCHEMA limit_mgmt IS 'Schema quản lý hạn mức giao dịch (HMGD), khách hàng và lệnh';

-- 2. Bảng Danh mục HMGD (3 trường: ID, Giá Trị, Thời hạn)
CREATE TABLE IF NOT EXISTS limit_mgmt.danh_muc_hmgd
(
    id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    thoi_han DATE           NOT NULL,
    gia_tri  NUMERIC(18, 2) NOT NULL,
    CONSTRAINT chk_danh_muc_hmgd_gia_tri CHECK (gia_tri >= 0)
);

COMMENT ON TABLE  limit_mgmt.danh_muc_hmgd          IS 'Danh mục hạn mức giao dịch và thời hạn hiệu lực';
COMMENT ON COLUMN limit_mgmt.danh_muc_hmgd.gia_tri  IS 'Mức trần tổng giao dịch tối đa (HMGD)';
COMMENT ON COLUMN limit_mgmt.danh_muc_hmgd.thoi_han IS 'Ngày cuối cùng hạn mức còn hiệu lực';

-- 3. Bảng Khách Hàng (5 trường: ID, Mã Khách Hàng, CIF, TGD, Danh Mục HMGD ID)
-- fillfactor = 80 chừa 20% page trống để UPDATE `tgd` chạy theo cơ chế HOT Update (không ghi lại Index)
-- autovacuum nhạy hơn (5%) để dọn dead tuples kịp thời, tránh table bloat
CREATE TABLE IF NOT EXISTS limit_mgmt.khach_hang
(
    id               BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    danh_muc_hmgd_id BIGINT         NOT NULL,
    tgd              NUMERIC(18, 2) NOT NULL DEFAULT 0.00,
    cif              VARCHAR(30)    NOT NULL,
    ma_khach_hang    VARCHAR(50)    NOT NULL,
    CONSTRAINT uq_khach_hang_ma_khach_hang UNIQUE (ma_khach_hang),
    CONSTRAINT uq_khach_hang_cif UNIQUE (cif),
    CONSTRAINT chk_khach_hang_tgd CHECK (tgd >= 0),
    CONSTRAINT chk_khach_hang_cif_not_blank CHECK (BTRIM(cif) <> ''),
    CONSTRAINT chk_khach_hang_ma_kh_not_blank CHECK (BTRIM(ma_khach_hang) <> ''),
    CONSTRAINT fk_khach_hang_danh_muc_hmgd FOREIGN KEY (danh_muc_hmgd_id)
        REFERENCES limit_mgmt.danh_muc_hmgd (id)
        ON UPDATE RESTRICT
        ON DELETE RESTRICT
)
WITH (
    fillfactor = 80,
    autovacuum_vacuum_scale_factor = 0.05,
    autovacuum_analyze_scale_factor = 0.02
);

COMMENT ON TABLE  limit_mgmt.khach_hang                  IS 'Hồ sơ khách hàng, tổng giao dịch lũy kế (TGD) và gói HMGD';
COMMENT ON COLUMN limit_mgmt.khach_hang.cif              IS 'Mã định danh duy nhất của khách hàng (CIF)';
COMMENT ON COLUMN limit_mgmt.khach_hang.tgd              IS 'Tổng giá trị giao dịch lũy kế (không đánh index để giữ HOT Update)';
COMMENT ON COLUMN limit_mgmt.khach_hang.danh_muc_hmgd_id IS 'Khóa ngoại tham chiếu danh mục HMGD';

-- 4. Bảng Lệnh (5 trường: ID, Mã Lệnh, CIF, Giá trị Giao Dịch, Ngày đặt lệnh)
-- Bảng append-only (chủ yếu INSERT) -> giữ mặc định fillfactor = 100 để tối ưu mật độ lưu trữ
CREATE TABLE IF NOT EXISTS limit_mgmt.lenh
(
    id                BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ngay_dat_lenh     DATE           NOT NULL DEFAULT CURRENT_DATE,
    gia_tri_giao_dich NUMERIC(18, 2) NOT NULL,
    cif               VARCHAR(30)    NOT NULL,
    ma_lenh           VARCHAR(50)    NOT NULL,
    CONSTRAINT uq_lenh_ma_lenh UNIQUE (ma_lenh),
    CONSTRAINT chk_lenh_gia_tri_gd CHECK (gia_tri_giao_dich > 0),
    CONSTRAINT chk_lenh_ma_lenh_not_blank CHECK (BTRIM(ma_lenh) <> ''),
    CONSTRAINT fk_lenh_khach_hang_cif FOREIGN KEY (cif)
        REFERENCES limit_mgmt.khach_hang (cif)
        ON UPDATE RESTRICT
        ON DELETE RESTRICT
);

COMMENT ON TABLE  limit_mgmt.lenh                   IS 'Bảng ghi nhận các lệnh giao dịch hợp lệ đã được tạo';
COMMENT ON COLUMN limit_mgmt.lenh.ma_lenh           IS 'Mã lệnh duy nhất (đóng vai trò Idempotency Key)';
COMMENT ON COLUMN limit_mgmt.lenh.gia_tri_giao_dich IS 'Giá trị giao dịch của lệnh (> 0)';
COMMENT ON COLUMN limit_mgmt.lenh.ngay_dat_lenh     IS 'Ngày đặt lệnh (theo múi giờ Asia/Ho_Chi_Minh)';

-- 5. Chiến lược Index tối ưu
-- 5.1 Index cho FK danh_muc_hmgd_id (tối ưu JOIN & kiểm tra ON DELETE RESTRICT)
CREATE INDEX IF NOT EXISTS idx_khach_hang_danh_muc_hmgd_id
    ON limit_mgmt.khach_hang (danh_muc_hmgd_id);

-- 5.2 Covering Index trên `lenh`: truy vấn lịch sử & đối soát SUM(gia_tri_giao_dich)
--     chạy trực tiếp bằng Index-Only Scan không cần đọc Heap table
CREATE INDEX IF NOT EXISTS idx_lenh_cif_ngay_covering
    ON limit_mgmt.lenh (cif, ngay_dat_lenh DESC)
    INCLUDE (gia_tri_giao_dich);
