-- ============================================================================
-- BƯỚC 4: STORED PROCEDURES TỐI ƯU PRODUCTION (CHẠY TRÊN DB [transaction_limit_db])
-- Tối ưu áp dụng:
--   1. SET search_path = limit_mgmt, pg_temp ở cấp Procedure (bảo mật & ổn định)
--   2. Single-Pass Locking (FOR UPDATE OF kh) trong sp_xu_ly_dat_lenh:
--      - Giảm từ 3 lần đọc DB xuống 1 lần đọc duy nhất (tăng 2-3x throughput)
--      - Chỉ khóa dòng trên `khach_hang`, KHÔNG khóa `danh_muc_hmgd`
--   3. INSERT ... ON CONFLICT (ma_lenh) DO NOTHING RETURNING id:
--      - Triệt tiêu Subtransaction (BEGIN ... EXCEPTION) gây nghẽn SubtransControlLock
--      - Bỏ câu IF EXISTS thừa -> giảm 1 lượt quét unique index
--   4. SET LOCAL lock_timeout = '3s' ngăn treo cạn kiệt Connection Pool
--   5. Tách biệt code deploy (file này) và script test (test_stored_procedure.sql)
-- ============================================================================

-- ============================================================================
-- SP 1: CHECK THỜI HẠN GIAO DỊCH
-- + Thời hạn HMGD >= Ngày đặt lệnh => PASS
-- + Thời hạn HMGD <  Ngày đặt lệnh => FAIL
-- ============================================================================
CREATE OR REPLACE PROCEDURE limit_mgmt.sp_check_thoi_han_giao_dich(
    IN  p_cif            VARCHAR,
    IN  p_ngay_dat_lenh  DATE,
    OUT o_ket_qua        VARCHAR,
    OUT o_ma_loi         VARCHAR,
    OUT o_thong_bao      TEXT
)
    LANGUAGE plpgsql
    SET search_path = limit_mgmt, pg_temp
AS $$
DECLARE
    v_cif_clean VARCHAR(30);
    v_thoi_han  DATE;
BEGIN
    v_cif_clean := NULLIF(BTRIM(p_cif), '');

    IF v_cif_clean IS NULL THEN
        o_ket_qua   := 'FAIL';
        o_ma_loi    := 'INVALID_CIF';
        o_thong_bao := 'CIF không được để trống.';
        RETURN;
    END IF;

    IF p_ngay_dat_lenh IS NULL THEN
        o_ket_qua   := 'FAIL';
        o_ma_loi    := 'INVALID_ORDER_DATE';
        o_thong_bao := 'Ngày đặt lệnh không được để trống.';
        RETURN;
    END IF;

    SELECT dm.thoi_han
    INTO   v_thoi_han
    FROM   limit_mgmt.khach_hang kh
               INNER JOIN limit_mgmt.danh_muc_hmgd dm
                          ON dm.id = kh.danh_muc_hmgd_id
    WHERE  kh.cif = v_cif_clean;

    IF NOT FOUND THEN
        o_ket_qua   := 'FAIL';
        o_ma_loi    := 'CUSTOMER_OR_LIMIT_NOT_FOUND';
        o_thong_bao := FORMAT('Không tìm thấy khách hàng hoặc danh mục HMGD cho CIF [%s].', v_cif_clean);
        RETURN;
    END IF;

    IF v_thoi_han >= p_ngay_dat_lenh THEN
        o_ket_qua   := 'PASS';
        o_ma_loi    := 'OK';
        o_thong_bao := FORMAT(
                'Thời hạn HMGD hợp lệ (Thời hạn: %s >= Ngày đặt lệnh: %s).',
                v_thoi_han, p_ngay_dat_lenh
                       );
    ELSE
        o_ket_qua   := 'FAIL';
        o_ma_loi    := 'EXPIRED_LIMIT';
        o_thong_bao := FORMAT(
                'Thời hạn HMGD đã hết hiệu lực (Thời hạn: %s < Ngày đặt lệnh: %s).',
                v_thoi_han, p_ngay_dat_lenh
                       );
    END IF;
END;
$$;

-- ============================================================================
-- SP 2: CHECK HẠN MỨC GIAO DỊCH
-- + TGD + Giá trị Giao Dịch <= HMGD => PASS
-- + TGD + Giá trị Giao Dịch >  HMGD => FAIL
-- ============================================================================
CREATE OR REPLACE PROCEDURE limit_mgmt.sp_check_han_muc_giao_dich(
    IN  p_cif                VARCHAR,
    IN  p_gia_tri_giao_dich  NUMERIC(18, 2),
    OUT o_ket_qua            VARCHAR,
    OUT o_ma_loi             VARCHAR,
    OUT o_thong_bao          TEXT
)
    LANGUAGE plpgsql
    SET search_path = limit_mgmt, pg_temp
AS $$
DECLARE
    v_cif_clean   VARCHAR(30);
    v_tgd         NUMERIC(18, 2);
    v_han_muc     NUMERIC(18, 2);
    v_tong_sau_gd NUMERIC(18, 2);
BEGIN
    v_cif_clean := NULLIF(BTRIM(p_cif), '');

    IF v_cif_clean IS NULL THEN
        o_ket_qua   := 'FAIL';
        o_ma_loi    := 'INVALID_CIF';
        o_thong_bao := 'CIF không được để trống.';
        RETURN;
    END IF;

    IF p_gia_tri_giao_dich IS NULL OR p_gia_tri_giao_dich <= 0 THEN
        o_ket_qua   := 'FAIL';
        o_ma_loi    := 'INVALID_AMOUNT';
        o_thong_bao := 'Giá trị giao dịch phải lớn hơn 0.';
        RETURN;
    END IF;

    SELECT kh.tgd, dm.gia_tri
    INTO   v_tgd, v_han_muc
    FROM   limit_mgmt.khach_hang kh
               INNER JOIN limit_mgmt.danh_muc_hmgd dm
                          ON dm.id = kh.danh_muc_hmgd_id
    WHERE  kh.cif = v_cif_clean;

    IF NOT FOUND THEN
        o_ket_qua   := 'FAIL';
        o_ma_loi    := 'CUSTOMER_OR_LIMIT_NOT_FOUND';
        o_thong_bao := FORMAT('Không tìm thấy khách hàng hoặc danh mục HMGD cho CIF [%s].', v_cif_clean);
        RETURN;
    END IF;

    v_tong_sau_gd := COALESCE(v_tgd, 0.00) + p_gia_tri_giao_dich;

    IF v_tong_sau_gd <= v_han_muc THEN
        o_ket_qua   := 'PASS';
        o_ma_loi    := 'OK';
        o_thong_bao := FORMAT(
                'Hạn mức giao dịch hợp lệ (TGD %s + GD %s = %s <= HMGD %s).',
                v_tgd, p_gia_tri_giao_dich, v_tong_sau_gd, v_han_muc
                       );
    ELSE
        o_ket_qua   := 'FAIL';
        o_ma_loi    := 'EXCEED_LIMIT';
        o_thong_bao := FORMAT(
                'Vượt hạn mức giao dịch (TGD %s + GD %s = %s > HMGD %s).',
                v_tgd, p_gia_tri_giao_dich, v_tong_sau_gd, v_han_muc
                       );
    END IF;
END;
$$;

-- ============================================================================
-- SP 3: CHECK TỔNG HỢP THỜI HẠN & HMGD -> TẠO LỆNH (YES) HOẶC HỦY LỆNH (NO)
-- + TH1: Pass, Pass               => YES, Tạo Lệnh & Cộng dồn TGD
-- + TH2: Chỉ cần 1 điều kiện Fail => NO,  Hủy Lệnh
-- ============================================================================
CREATE OR REPLACE PROCEDURE limit_mgmt.sp_xu_ly_dat_lenh(
    IN  p_ma_lenh            VARCHAR,
    IN  p_cif                VARCHAR,
    IN  p_gia_tri_giao_dich  NUMERIC(18, 2),
    IN  p_ngay_dat_lenh      DATE,
    OUT o_quyet_dinh         VARCHAR,
    OUT o_trang_thai         VARCHAR,
    OUT o_lenh_id            BIGINT,
    OUT o_thong_bao          TEXT
)
    LANGUAGE plpgsql
    SET search_path = limit_mgmt, pg_temp
AS $$
DECLARE
    v_cif_clean     VARCHAR(30);
    v_ma_lenh_clean VARCHAR(50);

    v_khach_hang_id BIGINT;
    v_tgd           NUMERIC(18, 2);
    v_han_muc       NUMERIC(18, 2);
    v_thoi_han      DATE;
    v_tong_sau_gd   NUMERIC(18, 2);

    v_pass_thoi_han BOOLEAN;
    v_pass_han_muc  BOOLEAN;
    v_kq_thoi_han   VARCHAR;
    v_kq_han_muc    VARCHAR;
BEGIN
    o_lenh_id       := NULL;
    v_cif_clean     := NULLIF(BTRIM(p_cif), '');
    v_ma_lenh_clean := NULLIF(BTRIM(p_ma_lenh), '');

    -- 1. Boundary Validation (Fail-fast trước khi chạm DB/Lock)
    IF v_ma_lenh_clean IS NULL THEN
        o_quyet_dinh := 'NO';
        o_trang_thai := 'HUY_LENH';
        o_thong_bao  := 'Mã lệnh không được để trống.';
        RETURN;
    END IF;

    IF v_cif_clean IS NULL OR p_ngay_dat_lenh IS NULL
       OR p_gia_tri_giao_dich IS NULL OR p_gia_tri_giao_dich <= 0 THEN
        o_quyet_dinh := 'NO';
        o_trang_thai := 'HUY_LENH';
        o_thong_bao  := 'Dữ liệu đầu vào không hợp lệ (CIF, ngày đặt lệnh hoặc giá trị giao dịch <= 0).';
        RETURN;
    END IF;

    -- 2. Chống treo Connection Pool nếu dòng CIF đang bị tranh chấp lock kéo dài
    SET LOCAL lock_timeout = '3s';

    -- 3. Single-Pass Query + Pessimistic Row Lock (chỉ khóa dòng trên khach_hang)
    --    Lấy trọn bộ id, tgd, gia_tri, thoi_han trong 1 lượt đọc thay vì 3 lượt
    SELECT kh.id, kh.tgd, dm.gia_tri, dm.thoi_han
    INTO   v_khach_hang_id, v_tgd, v_han_muc, v_thoi_han
    FROM   limit_mgmt.khach_hang kh
               INNER JOIN limit_mgmt.danh_muc_hmgd dm
                          ON dm.id = kh.danh_muc_hmgd_id
    WHERE  kh.cif = v_cif_clean
    FOR UPDATE OF kh;

    IF NOT FOUND THEN
        o_quyet_dinh := 'NO';
        o_trang_thai := 'HUY_LENH';
        o_thong_bao  := FORMAT('Không tìm thấy khách hàng hoặc danh mục HMGD cho CIF [%s].', v_cif_clean);
        RETURN;
    END IF;

    -- 4. Đánh giá đồng thời 2 điều kiện trên cùng 1 bản chụp dữ liệu đã khóa
    v_tong_sau_gd   := COALESCE(v_tgd, 0.00) + p_gia_tri_giao_dich;
    v_pass_thoi_han := (v_thoi_han >= p_ngay_dat_lenh);
    v_pass_han_muc  := (v_tong_sau_gd <= v_han_muc);

    v_kq_thoi_han   := CASE WHEN v_pass_thoi_han THEN 'PASS' ELSE 'FAIL' END;
    v_kq_han_muc    := CASE WHEN v_pass_han_muc  THEN 'PASS' ELSE 'FAIL' END;

    -- 5. Quyết định TH1 (Pass, Pass => YES Tạo Lệnh) vs TH2 (Có ít nhất 1 Fail => NO Hủy Lệnh)
    IF v_pass_thoi_han AND v_pass_han_muc THEN
        -- Idempotent Insert không dùng BEGIN...EXCEPTION (tránh chi phí Subtransaction)
        INSERT INTO limit_mgmt.lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh)
        VALUES (v_ma_lenh_clean, v_cif_clean, p_gia_tri_giao_dich, p_ngay_dat_lenh)
        ON CONFLICT (ma_lenh) DO NOTHING
        RETURNING id INTO o_lenh_id;

        IF o_lenh_id IS NULL THEN
            o_quyet_dinh := 'NO';
            o_trang_thai := 'HUY_LENH';
            o_thong_bao  := FORMAT('Hủy lệnh: Mã lệnh [%s] đã tồn tại trong hệ thống (DUPLICATE_ORDER_CODE).', v_ma_lenh_clean);
            RETURN;
        END IF;

        -- Cập nhật TGD theo PK (tận dụng HOT Update vì cột tgd không nằm trong index nào)
        UPDATE limit_mgmt.khach_hang
        SET    tgd = tgd + p_gia_tri_giao_dich
        WHERE  id  = v_khach_hang_id;

        o_quyet_dinh := 'YES';
        o_trang_thai := 'TAO_LENH';
        o_thong_bao  := FORMAT(
                'Tạo lệnh [%s] thành công (ID=%s). Thời hạn: %s >= %s | TGD mới: %s <= HMGD: %s.',
                v_ma_lenh_clean, o_lenh_id, v_thoi_han, p_ngay_dat_lenh, v_tong_sau_gd, v_han_muc
                        );
    ELSE
        o_quyet_dinh := 'NO';
        o_trang_thai := 'HUY_LENH';
        o_lenh_id    := NULL;
        o_thong_bao  := FORMAT(
                'Hủy lệnh [%s] — Thời hạn: [%s] (Hạn %s vs Ngày đặt %s) | Hạn mức: [%s] (TGD %s + GD %s = %s vs HMGD %s).',
                v_ma_lenh_clean, v_kq_thoi_han, v_thoi_han, p_ngay_dat_lenh,
                v_kq_han_muc, v_tgd, p_gia_tri_giao_dich, v_tong_sau_gd, v_han_muc
                        );
    END IF;
END;
$$;
