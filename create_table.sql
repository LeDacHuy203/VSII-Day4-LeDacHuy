


-- 1. Bảng danh mục hạn mức giao dịch
CREATE TABLE danh_muc_hmgd (
                               id SERIAL PRIMARY KEY,
                               gia_tri NUMERIC(18,2) NOT NULL,
                               thoi_han DATE NOT NULL
);

-- 2. Bảng khách hàng
CREATE TABLE khach_hang (
                            id SERIAL PRIMARY KEY,
                            ma_khach_hang VARCHAR(50),
                            cif VARCHAR(50) UNIQUE NOT NULL,
                            tgd NUMERIC(18,2) DEFAULT 0,
                            danh_muc_hmgd_id INT REFERENCES danh_muc_hmgd(id)
);

-- 3. Bảng lệnh giao dịch
CREATE TABLE lenh (
                      id SERIAL PRIMARY KEY,
                      ma_lenh VARCHAR(50),
                      cif VARCHAR(50) REFERENCES khach_hang(cif),
                      gia_tri_giao_dich NUMERIC(18,2),
                      ngay_dat_lenh DATE
);--