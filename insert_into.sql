


-- Danh mục hạn mức
INSERT INTO danh_muc_hmgd (gia_tri, thoi_han)
VALUES
    (100000000, '2026-12-31'),
    (50000000, '2026-06-30');

-- Khách hàng
INSERT INTO khach_hang
(ma_khach_hang, cif, tgd, danh_muc_hmgd_id)
VALUES
    ('KH001', 'CIF001', 50000000, 1),
    ('KH002', 'CIF002', 45000000, 2);
