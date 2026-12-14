-- ============================================================================
-- BƯỚC 1: TẠO DATABASE & CẤU HÌNH CHUẨN PRODUCTION (CHẠY TRÊN DB [postgres])
-- ============================================================================
CREATE DATABASE transaction_limit_db;

-- Thiết lập múi giờ Việt Nam (tránh lỗi lệch CURRENT_DATE từ 00:00 - 07:00 sáng)
-- và search_path mặc định cho mọi kết nối tới transaction_limit_db
ALTER DATABASE transaction_limit_db SET timezone = 'Asia/Ho_Chi_Minh';
ALTER DATABASE transaction_limit_db SET search_path TO limit_mgmt, public;
