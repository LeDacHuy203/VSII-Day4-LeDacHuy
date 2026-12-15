-- Procedure 1 – CHECK thời hạn giao dịch
-- Yêu cầu: Truyền vào CIF và ngày đặt lệnh.
--
-- Các bước xử lý:
-- 1. Nhận CIF.
-- 2. Tìm khách hàng theo CIF.
-- 3. Lấy thoi_han từ bảng danh_muc_hmgd.
-- 4. So sánh thời hạn với ngày đặt lệnh.
-- 5. Trả về PASS hoặc FAIL.


CREATE OR REPLACE PROCEDURE check_thoi_han(
    IN p_cif VARCHAR(50),
    IN p_ngay_dat_lenh DATE,
    OUT p_ket_qua BOOLEAN,
    OUT p_thong_bao TEXT
)
    LANGUAGE plpgsql
AS
$$
DECLARE
    v_thoi_han DATE;
BEGIN
    -- Tìm thời hạn của khách hàng
    SELECT dm.thoi_han
    INTO v_thoi_han
    FROM khach_hang kh
             JOIN danh_muc_hmgd dm
                  ON kh.danh_muc_hmgd_id = dm.id
    WHERE kh.cif = p_cif;

    -- Kiểm tra CIF có tồn tại không
    IF NOT FOUND THEN
        p_ket_qua := FALSE;
        p_thong_bao := 'Không tìm thấy khách hàng';
        RETURN;
    END IF;

    -- So sánh thời hạn
    IF v_thoi_han >= p_ngay_dat_lenh THEN
        p_ket_qua := TRUE;
        p_thong_bao := 'PASS - Còn thời hạn giao dịch';
    ELSE
        p_ket_qua := FALSE;
        p_thong_bao := 'FAIL - Đã hết thời hạn giao dịch';
    END IF;
END;
$$;
-- Procedure 2 – CHECK hạn mức giao dịch
-- Yêu cầu: Truyền vào CIF và giá trị giao dịch.
--
-- Các bước xử lý:
-- 1. Nhận CIF và giá trị giao dịch.
-- 2. Tìm khách hàng.
-- 3. Lấy TGD hiện tại.
-- 4. Lấy giá trị hạn mức từ bảng danh mục.
-- 5. So sánh tổng giao dịch mới với hạn mức.

CREATE OR REPLACE PROCEDURE check_han_muc(
    p_cif VARCHAR(50),
    p_gia_tri_giao_dich NUMERIC(18, 2),
    OUT p_ket_qua BOOLEAN,
    OUT p_thong_bao TEXT
)
    LANGUAGE plpgsql
AS
$$
DECLARE
    v_tgd     NUMERIC(18, 2);
    v_han_muc NUMERIC(18, 2);
BEGIN
    -- Lấy tổng giao dọch và hạn mức khách hàng
    SELECT kh.tgd, dm.gia_tri
    INTO v_tgd, v_han_muc
    FROM khach_hang kh
             JOIN danh_muc_hmgd dm
                  ON kh.danh_muc_hmgd_id = dm.id
    WHERE kh.cif = p_cif;

    -- Kiểm tra CIF có tồn tại không
    IF NOT FOUND THEN
        p_ket_qua := FALSE;
        p_thong_bao := 'Không tìm thấy khách hàng';
        RETURN;
    END IF;

    -- Kiểm tra giá trị giao dịch
    IF p_gia_tri_giao_dich <= 0 THEN
        p_ket_qua := FALSE;
        p_thong_bao := 'FAIL - Giá trị giao dịch không hợp lệ';
        RETURN;
    END IF;

    -- Kiểm tra hạn mức
    IF (v_tgd + p_gia_tri_giao_dich) <= v_han_muc THEN
        p_ket_qua := TRUE;
        p_thong_bao := 'PASS - Trong hạn mức giao dịch';
    ELSE
        p_ket_qua := FALSE;
        p_thong_bao := 'FAIL - Vượt hạn mức giao dịch';
    END IF;
END;
$$;

--Procedure 3 – CHECK thời hạn và hạn mức, sau đó tạo lệnh

CREATE OR REPLACE PROCEDURE tao_lenh_giao_dich(
    IN p_ma_lenh VARCHAR(50),
    IN p_cif VARCHAR(50),
    IN p_gia_tri_giao_dich NUMERIC(18,2),
    IN p_ngay_dat_lenh DATE,
    OUT p_ket_qua BOOLEAN,
    OUT p_thong_bao TEXT
)
    LANGUAGE plpgsql
AS $$
DECLARE
    v_id_khach_hang INT;

    v_pass_thoi_han BOOLEAN;
    v_pass_han_muc BOOLEAN;

    v_msg_thoi_han TEXT;
    v_msg_han_muc TEXT;
BEGIN
    -- Khóa bản ghi khách hàng để tránh
    -- hai giao dịch đồng thời vượt hạn mức
    SELECT id
    INTO v_id_khach_hang
    FROM khach_hang
    WHERE cif = p_cif
        FOR UPDATE;

    IF NOT FOUND THEN
        p_ket_qua := FALSE;
        p_thong_bao := 'Không tìm thấy khách hàng';
        RETURN;
    END IF;

    -- Kiểm tra thời hạn
    CALL check_thoi_han(
            p_cif,
            p_ngay_dat_lenh,
            v_pass_thoi_han,
            v_msg_thoi_han
         );

    -- Kiểm tra hạn mức
    CALL check_han_muc(
            p_cif,
            p_gia_tri_giao_dich,
            v_pass_han_muc,
            v_msg_han_muc
         );

    -- Cả hai điều kiện đều PASS
    IF v_pass_thoi_han = TRUE
        AND v_pass_han_muc = TRUE THEN

        -- Tạo lệnh
        INSERT INTO lenh (
            ma_lenh,
            cif,
            gia_tri_giao_dich,
            ngay_dat_lenh
        )
        VALUES (
                   p_ma_lenh,
                   p_cif,
                   p_gia_tri_giao_dich,
                   p_ngay_dat_lenh
               );

        -- Cập nhật tổng giao dịch
        UPDATE khach_hang
        SET tgd = tgd + p_gia_tri_giao_dich
        WHERE id = v_id_khach_hang;

        p_ket_qua := TRUE;
        p_thong_bao := 'PASS - Tạo lệnh thành công';

    ELSE
        p_ket_qua := FALSE;

        p_thong_bao :=
                'FAIL - Không tạo lệnh. ' ||
                v_msg_thoi_han || '; ' ||
                v_msg_han_muc;
    END IF;
END;
$$;

