# Tài Liệu Phân Tích Nghiệp Vụ & Thiết Kế PostgreSQL: Quản Lý Hạn Mức Giao Dịch (HMGD) và Đặt Lệnh

- **Phiên bản tài liệu:** 1.0
- **Hệ quản trị CSDL mục tiêu:** PostgreSQL 14+ (khuyến nghị PostgreSQL 15/16 LTS)
- **Phạm vi:** Phân tích nghiệp vụ, mô hình dữ liệu quan hệ (ERD), đặc tả quy tắc nghiệp vụ, thiết kế Stored Procedures (`PL/pgSQL`), kịch bản kiểm thử và phản biện kiến trúc production.

---

## 1. Tổng Quan Bài Toán, Phạm Vi & Giả Định Nghiệp Vụ

### 1.1 Mục tiêu nghiệp vụ
Xây dựng cơ chế kiểm soát rủi ro giao dịch cho khách hàng trước khi ghi nhận lệnh mới vào hệ thống, dựa trên **Hạn mức giao dịch (HMGD)** và **Thời hạn hiệu lực** đã cấp phát theo từng danh mục:
1. Kiểm tra **Thời hạn giao dịch** của khách hàng tại ngày đặt lệnh.
2. Kiểm tra **Hạn mức giao dịch** khả dụng của khách hàng khi cộng dồn lệnh mới.
3. Tổng hợp kết quả để ra quyết định **Tạo Lệnh (`YES`)** hoặc **Hủy Lệnh (`NO`)** một cách nguyên tử (atomic) và an toàn trong môi trường đa luồng.

### 1.2 Phân rã năng lực (Capability Map)

| Module ID | Tên Năng Lực (Bounded Context) | Trách nhiệm cốt lõi | Phụ thuộc | Thứ tự triển khai |
| :--- | :--- | :--- | :--- | :---: |
| `limit-catalog` | Danh mục Hạn mức Giao dịch | Quản lý cấu hình các gói hạn mức (`gia_tri`, `thoi_han`) | Không | 1 |
| `customer-profile` | Hồ sơ Khách hàng & Dư nợ TGD | Quản lý định danh duy nhất `CIF`, liên kết gói HMGD và theo dõi `TGD` lũy kế | `limit-catalog` | 2 |
| `limit-validation` | Kiểm tra Điều kiện Giao dịch | Đóng gói logic kiểm tra Thời hạn (`sp_check_thoi_han_giao_dich`) và Hạn mức (`sp_check_han_muc_giao_dich`) | `limit-catalog`, `customer-profile` | 3 |
| `order-execution` | Xử lý Đặt Lệnh & Cập nhật TGD | Điều phối kiểm tra, khóa đồng thời, tạo lệnh hoặc hủy lệnh, cập nhật `TGD` (`sp_xu_ly_dat_lenh`) | `limit-validation` | 4 |

### 1.3 Các giả định nghiệp vụ & kỹ thuật (Surface Assumptions)
Trước khi triển khai xuống CSDL, các giả định sau được chốt làm cơ sở thiết kế (cần xác nhận lại với Business Owner nếu đưa lên Core Production):
1. **Cập nhật `TGD` khi Tạo Lệnh thành công:** Khi `TH1 (Pass, Pass => YES Tạo Lệnh)` xảy ra, hệ thống **bắt buộc cộng dồn** `gia_tri_giao_dich` vào `khach_hang.tgd` trong cùng một transaction. Nếu không cập nhật `tgd`, các lệnh đặt tiếp theo sẽ kiểm tra trên số dư cũ dẫn đến vượt hạn mức.
2. **Định nghĩa điều kiện `TH2`:** Câu mô tả *"Chỉ một điều kiện Fail => No, Hủy Lệnh"* được hiểu chuẩn xác là **chỉ cần ít nhất 1 trong 2 điều kiện Fail** (`Pass/Fail`, `Fail/Pass`, hoặc `Fail/Fail`) thì đều trả kết quả `NO - Hủy Lệnh`.
3. **Cơ chế "Hủy Lệnh" trên Schema lõi 5 trường:** Do bảng `lenh` theo đề bài không có cột `trang_thai`, khi kết quả là `NO - Hủy Lệnh`, hệ thống **không chèn bản ghi vào bảng `lenh`** và **không thay đổi `tgd`**. *(Xem Mục 7 — ADR-02 nếu nghiệp vụ ngân hàng yêu cầu lưu vết lệnh bị từ chối để Audit).*
4. **Đơn vị thời gian & tiền tệ:**
   - `thoi_han` và `ngay_dat_lenh` sử dụng kiểu `DATE` (so sánh theo ngày lịch, tránh lệch giờ `00:00:00` vs `23:59:59`).
   - Tiền tệ (`gia_tri`, `tgd`, `gia_tri_giao_dich`) sử dụng `NUMERIC(18, 2)` để đảm bảo độ chính xác tuyệt đối, không dùng kiểu số thực dấu phẩy động (`FLOAT`/`DOUBLE`).
5. **Tính dương của giao dịch:** Mọi lệnh hợp lệ đều có `gia_tri_giao_dich > 0`. Các lệnh `<= 0` hoặc `NULL` bị chặn ngay tại lớp kiểm tra đầu vào (Boundary Validation).

---

## 2. Mô Hình Dữ Liệu Quan Hệ (PostgreSQL Data Modeling)

### 2.1 Sơ đồ Thực thể Liên kết (ERD)

```mermaid
erDiagram
    DANH_MUC_HMGD ||--o{ KHACH_HANG : "ap_dung_cho (1-N)"
    KHACH_HANG ||--o{ LENH : "dat_lenh_theo_CIF (1-N)"

    DANH_MUC_HMGD {
        bigint id PK "Khoa chinh tu tang"
        numeric gia_tri "Han muc giao dich (>= 0)"
        date thoi_han "Ngay het han hieu luc HMGD"
    }

    KHACH_HANG {
        bigint id PK "Khoa chinh tu tang"
        varchar ma_khach_hang UK "Ma khach hang duy nhat"
        varchar cif UK "Ma dinh danh duy nhat (Unique Key)"
        numeric tgd "Tong giao dich luy ke (>= 0)"
        bigint danh_muc_hmgd_id FK "Tham chieu danh_muc_hmgd(id)"
    }

    LENH {
        bigint id PK "Khoa chinh tu tang"
        varchar ma_lenh UK "Ma lenh duy nhat (Idempotency Key)"
        varchar cif FK "Tham chieu khach_hang(cif)"
        numeric gia_tri_giao_dich "Gia tri lenh (> 0)"
        date ngay_dat_lenh "Ngay thuc hien dat lenh"
    }
```

### 2.2 Từ điển Dữ liệu (Data Dictionary)

#### 1. Bảng `danh_muc_hmgd` (Danh mục Hạn mức Giao dịch)
| Trường nghiệp vụ | Tên cột SQL | Kiểu dữ liệu PostgreSQL | Ràng buộc | Mô tả |
| :--- | :--- | :--- | :--- | :--- |
| ID | `id` | `BIGINT` | `PRIMARY KEY`, `GENERATED ALWAYS AS IDENTITY` | Khóa chính định danh danh mục HMGD |
| Giá Trị | `gia_tri` | `NUMERIC(18, 2)` | `NOT NULL`, `CHECK (gia_tri >= 0)` | Mức trần tổng giá trị giao dịch tối đa được phép |
| Thời hạn | `thoi_han` | `DATE` | `NOT NULL` | Ngày cuối cùng danh mục HMGD còn hiệu lực (bao gồm ngày này) |

#### 2. Bảng `khach_hang` (Khách Hàng)
| Trường nghiệp vụ | Tên cột SQL | Kiểu dữ liệu PostgreSQL | Ràng buộc | Mô tả |
| :--- | :--- | :--- | :--- | :--- |
| ID | `id` | `BIGINT` | `PRIMARY KEY`, `GENERATED ALWAYS AS IDENTITY` | Khóa chính nội bộ của khách hàng |
| Mã Khách Hàng | `ma_khach_hang` | `VARCHAR(50)` | `NOT NULL`, `UNIQUE` | Mã nghiệp vụ khách hàng |
| CIF | `cif` | `VARCHAR(30)` | `NOT NULL`, `UNIQUE` | Mã định danh duy nhất khách hàng (Customer Information File) |
| TGD | `tgd` | `NUMERIC(18, 2)` | `NOT NULL`, `DEFAULT 0`, `CHECK (tgd >= 0)` | Tổng giá trị giao dịch đã thực hiện lũy kế |
| Danh Mục HMGD ID | `danh_muc_hmgd_id` | `BIGINT` | `NOT NULL`, `FK -> danh_muc_hmgd(id) ON DELETE RESTRICT` | Gói hạn mức giao dịch áp dụng cho khách hàng |

#### 3. Bảng `lenh` (Lệnh Giao Dịch)
| Trường nghiệp vụ | Tên cột SQL | Kiểu dữ liệu PostgreSQL | Ràng buộc | Mô tả |
| :--- | :--- | :--- | :--- | :--- |
| ID | `id` | `BIGINT` | `PRIMARY KEY`, `GENERATED ALWAYS AS IDENTITY` | Khóa chính của lệnh |
| Mã Lệnh | `ma_lenh` | `VARCHAR(50)` | `NOT NULL`, `UNIQUE` | Mã định danh lệnh duy nhất (chống đặt lệnh trùng) |
| CIF | `cif` | `VARCHAR(30)` | `NOT NULL`, `FK -> khach_hang(cif) ON DELETE RESTRICT` | Mã CIF của khách hàng đặt lệnh |
| Giá trị Giao Dịch | `gia_tri_giao_dich` | `NUMERIC(18, 2)` | `NOT NULL`, `CHECK (gia_tri_giao_dich > 0)` | Số tiền của lệnh giao dịch |
| Ngày đặt lệnh | `ngay_dat_lenh` | `DATE` | `NOT NULL`, `DEFAULT CURRENT_DATE` | Ngày thực hiện đặt lệnh |

### 2.3 Chiến lược Đánh chỉ mục (Indexing Strategy)
- `danh_muc_hmgd(id)`: B-Tree Primary Key Index (mặc định).
- `khach_hang(cif)`: Unique B-Tree Index — bắt buộc để tối ưu truy vấn tra cứu theo `CIF`, khóa dòng `FOR UPDATE`, và đáp ứng yêu cầu làm mục tiêu khóa ngoại từ bảng `lenh`.
- `khach_hang(danh_muc_hmgd_id)`: B-Tree Index — PostgreSQL không tự động tạo index cho cột FK; cần tạo tường minh để tối ưu `JOIN` và kiểm tra `ON DELETE RESTRICT`.
- `lenh(ma_lenh)`: Unique B-Tree Index — đảm bảo tính duy nhất của mã lệnh (Idempotency).
- `lenh(cif, ngay_dat_lenh DESC)`: Composite B-Tree Index (theo quy tắc *Leftmost Prefix*) — tối ưu truy vấn lịch sử giao dịch và đối soát `SUM(gia_tri_giao_dich)` theo khách hàng và khoảng ngày.

---

## 3. Đặc Tả Quy Tắc Nghiệp Vụ (Business Rules & Edge Cases)

### 3.1 Quy tắc kiểm tra Thời hạn Giao dịch (`BR-01`)
- **Đầu vào:** `p_cif` (CIF khách hàng), `p_ngay_dat_lenh` (Ngày đặt lệnh).
- **Truy xuất dữ liệu:** Lấy `danh_muc_hmgd.thoi_han` thông qua liên kết `khach_hang.danh_muc_hmgd_id = danh_muc_hmgd.id` với điều kiện `khach_hang.cif = p_cif`.
- **Công thức đánh giá:**
  - Nếu `thoi_han >= p_ngay_dat_lenh` → **`PASS`**
  - Nếu `thoi_han < p_ngay_dat_lenh` → **`FAIL`**

### 3.2 Quy tắc kiểm tra Hạn mức Giao dịch (`BR-02`)
- **Đầu vào:** `p_cif` (CIF khách hàng), `p_gia_tri_giao_dich` (Giá trị lệnh dự kiến).
- **Truy xuất dữ liệu:** Lấy `khach_hang.tgd` và `danh_muc_hmgd.gia_tri` theo `khach_hang.cif = p_cif`.
- **Công thức đánh giá:**
  - Tính tổng dự kiến: `TGD_du_kien = COALESCE(tgd, 0) + p_gia_tri_giao_dich`
  - Nếu `TGD_du_kien <= gia_tri` → **`PASS`**
  - Nếu `TGD_du_kien > gia_tri` → **`FAIL`**

### 3.3 Bảng Quyết định Tổng hợp (`BR-03` — Decision Table)

| Trường hợp | CHECK Thời hạn (`BR-01`) | CHECK Hạn mức (`BR-02`) | Quyết định | Hành động trên CSDL |
| :---: | :---: | :---: | :---: | :--- |
| **TH1** | **PASS** | **PASS** | **YES — Tạo Lệnh** | `INSERT` bản ghi vào `lenh` **và** `UPDATE khach_hang SET tgd = tgd + gia_tri_giao_dich` |
| **TH2.1** | **PASS** | **FAIL** | **NO — Hủy Lệnh** | Không tạo lệnh, không thay đổi `tgd`, trả chi tiết lý do vượt hạn mức |
| **TH2.2** | **FAIL** | **PASS** | **NO — Hủy Lệnh** | Không tạo lệnh, không thay đổi `tgd`, trả chi tiết lý do quá thời hạn |
| **TH2.3** | **FAIL** | **FAIL** | **NO — Hủy Lệnh** | Không tạo lệnh, không thay đổi `tgd`, trả đồng thời cả 2 lý do |

### 3.4 Phân tích Biên & Trường hợp Ngoại lệ (Boundary & Edge Cases)

| Mã Edge Case | Tình huống | Kết quả kỳ vọng | Cách xử lý trong PostgreSQL |
| :--- | :--- | :--- | :--- |
| `EC-01` | `p_cif` là `NULL` hoặc chuỗi rỗng/khoảng trắng | `FAIL` (`INVALID_INPUT`) | Validate bằng `NULLIF(BTRIM(p_cif), '') IS NULL` |
| `EC-02` | `p_cif` không tồn tại trong bảng `khach_hang` | `FAIL` (`CUSTOMER_NOT_FOUND`) | Kiểm tra biến trạng thái `NOT FOUND` sau câu `SELECT` |
| `EC-03` | `p_ngay_dat_lenh` là `NULL` | `FAIL` (`INVALID_DATE`) | Chặn ngay đầu procedure trước khi truy vấn |
| `EC-04` | `p_gia_tri_giao_dich` là `NULL` hoặc `<= 0` | `FAIL` (`INVALID_AMOUNT`) | Chặn đầu procedure + `CHECK (gia_tri_giao_dich > 0)` ở bảng `lenh` |
| `EC-05` | Giá trị biên đúng bằng hạn mức (`tgd + gia_tri_gd = gia_tri`) | `PASS` | Dùng toán tử `<=` đúng đặc tả |
| `EC-06` | Ngày đặt lệnh đúng bằng ngày hết hạn (`thoi_han = ngay_dat_lenh`) | `PASS` | Dùng toán tử `>=` đúng đặc tả |
| `EC-07` | Trùng `ma_lenh` (Client retry do timeout mạng) | `NO — Hủy Lệnh` (`DUPLICATE_ORDER_CODE`) | Ràng buộc `UNIQUE(ma_lenh)` + kiểm tra/bắt `unique_violation` |
| `EC-08` | 2 lệnh cùng `CIF` gửi đồng thời (Race Condition) | Lệnh đến trước xử lý xong mới tới lệnh sau | Khóa dòng `SELECT ... FROM khach_hang WHERE cif = p_cif FOR UPDATE` |

---

## 4. Sơ Đồ Luồng Xử Lý Nghiệp Vụ

### 4.1 Sơ đồ Hoạt động (Activity Flowchart)

```mermaid
flowchart TD
    Start(["Bắt đầu: Nhận yêu cầu Đặt Lệnh (MaLenh, CIF, GiaTriGD, NgayDatLenh)"]) --> ValidateInput{"Dữ liệu đầu vào hợp lệ?"}
    ValidateInput -- "Không" --> RejectInvalid["Trả về NO - Hủy Lệnh (INVALID_INPUT)"] --> EndNode(["Kết thúc"])

    ValidateInput -- "Có" --> LockRow["Khóa bản ghi Khách hàng theo CIF (SELECT ... FOR UPDATE)"]
    LockRow --> FoundCIF{"Tìm thấy CIF?"}
    FoundCIF -- "Không" --> RejectNotFound["Trả về NO - Hủy Lệnh (CUSTOMER_NOT_FOUND)"] --> EndNode

    FoundCIF -- "Có" --> CheckDup{"Mã lệnh đã tồn tại?"}
    CheckDup -- "Có" --> RejectDup["Trả về NO - Hủy Lệnh (DUPLICATE_ORDER_CODE)"] --> EndNode

    CheckDup -- "Không" --> CallSP1["Gọi SP1: CHECK Thời hạn HMGD >= Ngày đặt lệnh"]
    CallSP1 --> CallSP2["Gọi SP2: CHECK TGD + Giá trị GD <= HMGD"]
    CallSP2 --> EvalBoth{"Cả 2 điều kiện đều PASS?"}

    EvalBoth -- "Có (TH1: Pass, Pass)" --> InsertOrder["INSERT bản ghi mới vào bảng lenh"]
    InsertOrder --> UpdateTGD["UPDATE khach_hang: tgd = tgd + gia_tri_giao_dich"]
    UpdateTGD --> ReturnYes["Trả về YES - Tạo Lệnh thành công"] --> EndNode

    EvalBoth -- "Không (TH2: Có ít nhất 1 Fail)" --> ReturnNo["Trả về NO - Hủy Lệnh (kèm chi tiết lý do Fail)"] --> EndNode
```

### 4.2 Sơ đồ Tuần tự (Sequence Diagram)

```mermaid
sequenceDiagram
    autonumber
    actor Client as Hệ thống gọi / Ứng dụng
    participant SP_Main as sp_xu_ly_dat_lenh
    participant DB_KH as Bảng khach_hang & danh_muc_hmgd
    participant SP_Time as sp_check_thoi_han_giao_dich
    participant SP_Limit as sp_check_han_muc_giao_dich
    participant DB_Lenh as Bảng lenh

    Client->>SP_Main: CALL sp_xu_ly_dat_lenh(ma_lenh, cif, gia_tri_gd, ngay_dat_lenh)
    Note over SP_Main,DB_KH: Bắt đầu kiểm soát đồng thời trong Transaction
    SP_Main->>DB_KH: SELECT id FROM khach_hang WHERE cif = p_cif FOR UPDATE
    DB_KH-->>SP_Main: Đã khóa dòng khách hàng (chặn lệnh song song cùng CIF)

    SP_Main->>SP_Time: CALL sp_check_thoi_han_giao_dich(cif, ngay_dat_lenh)
    SP_Time->>DB_KH: Đọc thoi_han từ danh_muc_hmgd theo cif
    DB_KH-->>SP_Time: Trả về thoi_han
    SP_Time-->>SP_Main: Trả về PASS hoặc FAIL + lý do

    SP_Main->>SP_Limit: CALL sp_check_han_muc_giao_dich(cif, gia_tri_gd)
    SP_Limit->>DB_KH: Đọc tgd và gia_tri (HMGD) theo cif
    DB_KH-->>SP_Limit: Trả về tgd, gia_tri
    SP_Limit-->>SP_Main: Trả về PASS hoặc FAIL + lý do

    alt TH1: Thời hạn = PASS và Hạn mức = PASS
        SP_Main->>DB_Lenh: INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh)
        DB_Lenh-->>SP_Main: Trả về lenh.id
        SP_Main->>DB_KH: UPDATE khach_hang SET tgd = tgd + gia_tri_gd WHERE cif = p_cif
        DB_KH-->>SP_Main: Cập nhật thành công
        SP_Main-->>Client: o_quyet_dinh='YES', o_trang_thai='TAO_LENH', o_lenh_id
    else TH2: Có ít nhất 1 điều kiện FAIL
        Note over SP_Main,DB_Lenh: Không INSERT lệnh, không thay đổi TGD
        SP_Main-->>Client: o_quyet_dinh='NO', o_trang_thai='HUY_LENH', o_thong_bao chi tiết
    end
    Note over SP_Main,DB_KH: Kết thúc Transaction -> Tự động giải phóng Row Lock
```

---

## 5. Thiết Kế Kỹ Thuật & Mã Nguồn PostgreSQL

> **Lưu ý tương thích phiên bản:** Các Stored Procedure dưới đây sử dụng tham số `OUT` được hỗ trợ chuẩn từ **PostgreSQL 14 trở lên**. Nếu hệ thống chạy PostgreSQL 11–13, chỉ cần đổi từ khóa `OUT` thành `INOUT`.

### 5.1 Script Khởi tạo Schema (DDL & Indexes)

```sql
-- ============================================================================
-- 1. TẠO 3 BẢNG NGHIỆP VỤ CỐT LÕI
-- ============================================================================

-- Bảng 1: Danh mục HMGD (Hạn mức giao dịch)
CREATE TABLE IF NOT EXISTS danh_muc_hmgd (
    id          BIGINT          GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    gia_tri     NUMERIC(18, 2)  NOT NULL,
    thoi_han    DATE            NOT NULL,
    CONSTRAINT chk_danh_muc_hmgd_gia_tri CHECK (gia_tri >= 0)
);

COMMENT ON TABLE  danh_muc_hmgd          IS 'Danh mục cấu hình hạn mức giao dịch và thời hạn hiệu lực';
COMMENT ON COLUMN danh_muc_hmgd.gia_tri  IS 'Giá trị hạn mức giao dịch tối đa (HMGD)';
COMMENT ON COLUMN danh_muc_hmgd.thoi_han IS 'Ngày hết hạn hiệu lực của hạn mức giao dịch';

-- Bảng 2: Khách Hàng
CREATE TABLE IF NOT EXISTS khach_hang (
    id                  BIGINT          GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ma_khach_hang       VARCHAR(50)     NOT NULL,
    cif                 VARCHAR(30)     NOT NULL,
    tgd                 NUMERIC(18, 2)  NOT NULL DEFAULT 0.00,
    danh_muc_hmgd_id    BIGINT          NOT NULL,
    CONSTRAINT uq_khach_hang_ma_khach_hang  UNIQUE (ma_khach_hang),
    CONSTRAINT uq_khach_hang_cif            UNIQUE (cif),
    CONSTRAINT chk_khach_hang_tgd           CHECK (tgd >= 0),
    CONSTRAINT fk_khach_hang_danh_muc_hmgd  FOREIGN KEY (danh_muc_hmgd_id)
        REFERENCES danh_muc_hmgd (id)
        ON UPDATE RESTRICT
        ON DELETE RESTRICT
);

COMMENT ON TABLE  khach_hang                  IS 'Thông tin khách hàng, tổng giao dịch lũy kế và hạn mức áp dụng';
COMMENT ON COLUMN khach_hang.cif              IS 'Mã định danh duy nhất của khách hàng (Customer Information File)';
COMMENT ON COLUMN khach_hang.tgd              IS 'Tổng giá trị giao dịch lũy kế đã thực hiện';
COMMENT ON COLUMN khach_hang.danh_muc_hmgd_id IS 'Khóa ngoại tham chiếu danh mục HMGD';

-- Bảng 3: Lệnh
CREATE TABLE IF NOT EXISTS lenh (
    id                  BIGINT          GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    ma_lenh             VARCHAR(50)     NOT NULL,
    cif                 VARCHAR(30)     NOT NULL,
    gia_tri_giao_dich   NUMERIC(18, 2)  NOT NULL,
    ngay_dat_lenh       DATE            NOT NULL DEFAULT CURRENT_DATE,
    CONSTRAINT uq_lenh_ma_lenh          UNIQUE (ma_lenh),
    CONSTRAINT chk_lenh_gia_tri_gd      CHECK (gia_tri_giao_dich > 0),
    CONSTRAINT fk_lenh_khach_hang_cif   FOREIGN KEY (cif)
        REFERENCES khach_hang (cif)
        ON UPDATE RESTRICT
        ON DELETE RESTRICT
);

COMMENT ON TABLE  lenh                   IS 'Danh sách lệnh giao dịch đã được duyệt và tạo thành công';
COMMENT ON COLUMN lenh.ma_lenh           IS 'Mã lệnh duy nhất (đóng vai trò Idempotency Key)';
COMMENT ON COLUMN lenh.cif               IS 'CIF khách hàng đặt lệnh';
COMMENT ON COLUMN lenh.gia_tri_giao_dich IS 'Giá trị giao dịch của lệnh (> 0)';
COMMENT ON COLUMN lenh.ngay_dat_lenh     IS 'Ngày khách hàng đặt lệnh';

-- ============================================================================
-- 2. ĐÁNH CHỈ MỤC (INDEXES)
-- ============================================================================
CREATE INDEX IF NOT EXISTS idx_khach_hang_danh_muc_hmgd_id
    ON khach_hang (danh_muc_hmgd_id);

CREATE INDEX IF NOT EXISTS idx_lenh_cif_ngay_dat_lenh
    ON lenh (cif, ngay_dat_lenh DESC);
```

---

### 5.2 Stored Procedure 1: CHECK Thời hạn Giao dịch (`sp_check_thoi_han_giao_dich`)

```sql
CREATE OR REPLACE PROCEDURE sp_check_thoi_han_giao_dich(
    IN  p_cif            VARCHAR,
    IN  p_ngay_dat_lenh  DATE,
    OUT o_ket_qua        VARCHAR,
    OUT o_ma_loi         VARCHAR,
    OUT o_thong_bao      TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_thoi_han  DATE;
BEGIN
    -- 1. Kiểm tra dữ liệu đầu vào (Boundary Validation)
    IF NULLIF(BTRIM(p_cif), '') IS NULL THEN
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

    -- 2. Lấy Thời hạn từ Danh mục HMGD theo CIF khách hàng
    SELECT dm.thoi_han
    INTO   v_thoi_han
    FROM   khach_hang kh
    INNER JOIN danh_muc_hmgd dm
            ON dm.id = kh.danh_muc_hmgd_id
    WHERE  kh.cif = BTRIM(p_cif);

    IF NOT FOUND THEN
        o_ket_qua   := 'FAIL';
        o_ma_loi    := 'CUSTOMER_OR_LIMIT_NOT_FOUND';
        o_thong_bao := FORMAT('Không tìm thấy khách hàng hoặc danh mục HMGD cho CIF [%s].', BTRIM(p_cif));
        RETURN;
    END IF;

    -- 3. Đánh giá quy tắc thời hạn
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
```

---

### 5.3 Stored Procedure 2: CHECK Hạn mức Giao dịch (`sp_check_han_muc_giao_dich`)

```sql
CREATE OR REPLACE PROCEDURE sp_check_han_muc_giao_dich(
    IN  p_cif                VARCHAR,
    IN  p_gia_tri_giao_dich  NUMERIC(18, 2),
    OUT o_ket_qua            VARCHAR,
    OUT o_ma_loi             VARCHAR,
    OUT o_thong_bao          TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_tgd           NUMERIC(18, 2);
    v_han_muc       NUMERIC(18, 2);
    v_tong_sau_gd   NUMERIC(18, 2);
BEGIN
    -- 1. Kiểm tra dữ liệu đầu vào (Boundary Validation)
    IF NULLIF(BTRIM(p_cif), '') IS NULL THEN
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

    -- 2. Lấy Tổng giao dịch (TGD) của khách hàng và Giá trị HMGD
    SELECT kh.tgd, dm.gia_tri
    INTO   v_tgd, v_han_muc
    FROM   khach_hang kh
    INNER JOIN danh_muc_hmgd dm
            ON dm.id = kh.danh_muc_hmgd_id
    WHERE  kh.cif = BTRIM(p_cif);

    IF NOT FOUND THEN
        o_ket_qua   := 'FAIL';
        o_ma_loi    := 'CUSTOMER_OR_LIMIT_NOT_FOUND';
        o_thong_bao := FORMAT('Không tìm thấy khách hàng hoặc danh mục HMGD cho CIF [%s].', BTRIM(p_cif));
        RETURN;
    END IF;

    -- 3. Đánh giá quy tắc hạn mức: TGD + Giá trị giao dịch <= HMGD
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
```

---

### 5.4 Stored Procedure 3: CHECK Tổng hợp & Xử lý Tạo Lệnh / Hủy Lệnh (`sp_xu_ly_dat_lenh`)

```sql
CREATE OR REPLACE PROCEDURE sp_xu_ly_dat_lenh(
    IN  p_ma_lenh            VARCHAR,
    IN  p_cif                VARCHAR,
    IN  p_gia_tri_giao_dich  NUMERIC(18, 2),
    IN  p_ngay_dat_lenh      DATE,
    OUT o_quyet_dinh         VARCHAR,   -- 'YES' | 'NO'
    OUT o_trang_thai         VARCHAR,   -- 'TAO_LENH' | 'HUY_LENH'
    OUT o_lenh_id            BIGINT,    -- ID lệnh nếu tạo thành công, NULL nếu hủy
    OUT o_thong_bao          TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_cif_clean         VARCHAR(30);
    v_ma_lenh_clean     VARCHAR(50);
    v_khach_hang_id     BIGINT;

    v_kq_thoi_han       VARCHAR;
    v_ma_loi_thoi_han   VARCHAR;
    v_tb_thoi_han       TEXT;

    v_kq_han_muc        VARCHAR;
    v_ma_loi_han_muc    VARCHAR;
    v_tb_han_muc        TEXT;
BEGIN
    o_lenh_id := NULL;
    v_cif_clean     := NULLIF(BTRIM(p_cif), '');
    v_ma_lenh_clean := NULLIF(BTRIM(p_ma_lenh), '');

    -- 1. Kiểm tra dữ liệu đầu vào bắt buộc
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

    -- 2. Khóa dòng Khách hàng theo CIF để chống Race Condition (Pessimistic Locking)
    -- Chỉ khóa dòng trên bảng khach_hang, KHÔNG khóa danh_muc_hmgd để tránh nghẽn toàn hệ thống
    SELECT kh.id
    INTO   v_khach_hang_id
    FROM   khach_hang kh
    WHERE  kh.cif = v_cif_clean
    FOR UPDATE;

    IF NOT FOUND THEN
        o_quyet_dinh := 'NO';
        o_trang_thai := 'HUY_LENH';
        o_thong_bao  := FORMAT('Không tìm thấy khách hàng với CIF [%s].', v_cif_clean);
        RETURN;
    END IF;

    -- 3. Kiểm tra trùng mã lệnh (Idempotency Check - khớp luồng Flowchart)
    IF EXISTS (SELECT 1 FROM lenh WHERE ma_lenh = v_ma_lenh_clean) THEN
        o_quyet_dinh := 'NO';
        o_trang_thai := 'HUY_LENH';
        o_thong_bao  := FORMAT('Hủy lệnh: Mã lệnh [%s] đã tồn tại trong hệ thống (DUPLICATE_ORDER_CODE).', v_ma_lenh_clean);
        RETURN;
    END IF;

    -- 4. Gọi 2 Stored Procedure kiểm tra Thời hạn và Hạn mức
    CALL sp_check_thoi_han_giao_dich(
        v_cif_clean, p_ngay_dat_lenh,
        v_kq_thoi_han, v_ma_loi_thoi_han, v_tb_thoi_han
    );

    CALL sp_check_han_muc_giao_dich(
        v_cif_clean, p_gia_tri_giao_dich,
        v_kq_han_muc, v_ma_loi_han_muc, v_tb_han_muc
    );

    -- 5. Ra quyết định theo Bảng quyết định (TH1 vs TH2)
    IF v_kq_thoi_han = 'PASS' AND v_kq_han_muc = 'PASS' THEN
        -- TH1: Pass, Pass => YES Tạo Lệnh & Cập nhật TGD nguyên tử
        BEGIN
            INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh)
            VALUES (v_ma_lenh_clean, v_cif_clean, p_gia_tri_giao_dich, p_ngay_dat_lenh)
            RETURNING id INTO o_lenh_id;

            UPDATE khach_hang
            SET    tgd = tgd + p_gia_tri_giao_dich
            WHERE  id  = v_khach_hang_id;

            o_quyet_dinh := 'YES';
            o_trang_thai := 'TAO_LENH';
            o_thong_bao  := FORMAT(
                'Tạo lệnh [%s] thành công (ID=%s). %s | %s',
                v_ma_lenh_clean, o_lenh_id, v_tb_thoi_han, v_tb_han_muc
            );
        EXCEPTION
            WHEN unique_violation THEN
                -- Tự động rollback riêng lệnh INSERT lỗi; TGD không bị thay đổi
                o_quyet_dinh := 'NO';
                o_trang_thai := 'HUY_LENH';
                o_lenh_id    := NULL;
                o_thong_bao  := FORMAT('Hủy lệnh: Mã lệnh [%s] đã tồn tại trong hệ thống.', v_ma_lenh_clean);
        END;
    ELSE
        -- TH2: Ít nhất 1 điều kiện Fail => NO, Hủy Lệnh
        o_quyet_dinh := 'NO';
        o_trang_thai := 'HUY_LENH';
        o_lenh_id    := NULL;
        o_thong_bao  := FORMAT(
            'Hủy lệnh [%s] — Thời hạn: [%s] (%s) | Hạn mức: [%s] (%s)',
            v_ma_lenh_clean, v_kq_thoi_han, v_tb_thoi_han, v_kq_han_muc, v_tb_han_muc
        );
    END IF;
END;
$$;
```

> **Nguyên tắc Quản lý Transaction trong PostgreSQL:** Không đặt `COMMIT`/`ROLLBACK` cứng bên trong `sp_xu_ly_dat_lenh`. Khi gọi độc lập từ client (`CALL sp_xu_ly_dat_lenh(...)`), PostgreSQL tự commit giao dịch; khi gọi từ ứng dụng Backend (Spring Boot `@Transactional`), tầng ứng dụng làm chủ hoàn toàn ranh giới transaction để đảm bảo rollback đồng bộ nếu bước nghiệp vụ sau gặp lỗi.

---

## 6. Dữ Liệu Mẫu & Kịch Bản Kiểm Thử (Test Cases)

### 6.1 Tạo dữ liệu mẫu (Seed Data)

```sql
-- Danh mục HMGD
INSERT INTO danh_muc_hmgd (gia_tri, thoi_han) VALUES
    (100000000.00, DATE '2026-12-31'), -- ID 1: Hạn mức 100 triệu, còn hạn đến 31/12/2026
    ( 50000000.00, DATE '2026-11-30'); -- ID 2: Hạn mức 50 triệu, đã hết hạn sau 30/11/2026

-- Khách hàng
INSERT INTO khach_hang (ma_khach_hang, cif, tgd, danh_muc_hmgd_id) VALUES
    ('KH001', 'CIF000001', 60000000.00, 1), -- Còn hạn, dư hạn mức 40 triệu
    ('KH002', 'CIF000002', 20000000.00, 2); -- Hết hạn sau 30/11/2026, dư hạn mức 30 triệu
```

### 6.2 Kiểm thử trực tiếp từng Stored Procedure

```sql
-- Kiểm thử SP1: Check Thời hạn (Pass)
CALL sp_check_thoi_han_giao_dich('CIF000001', DATE '2026-12-14', NULL, NULL, NULL);

-- Kiểm thử SP1: Check Thời hạn (Fail - quá hạn)
CALL sp_check_thoi_han_giao_dich('CIF000002', DATE '2026-12-14', NULL, NULL, NULL);

-- Kiểm thử SP2: Check Hạn mức (Pass: 60M + 30M = 90M <= 100M)
CALL sp_check_han_muc_giao_dich('CIF000001', 30000000.00, NULL, NULL, NULL);

-- Kiểm thử SP2: Check Hạn mức (Fail: 60M + 50M = 110M > 100M)
CALL sp_check_han_muc_giao_dich('CIF000001', 50000000.00, NULL, NULL, NULL);
```

### 6.3 Bộ Kiểm thử Tổng hợp (`sp_xu_ly_dat_lenh`)

```sql
DO $$
DECLARE
    v_quyet_dinh  VARCHAR;
    v_trang_thai  VARCHAR;
    v_lenh_id     BIGINT;
    v_thong_bao   TEXT;
BEGIN
    -- TC1 (TH1: Pass, Pass) -> CIF000001 đặt 30M ngày 2026-12-14 (TGD: 60M -> 90M <= 100M)
    CALL sp_xu_ly_dat_lenh('ORD-001', 'CIF000001', 30000000.00, DATE '2026-12-14',
                           v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao);
    RAISE NOTICE 'TC1 (Pass,Pass)        => %, %, ID=%, %', v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao;

    -- TC2 (TH1: Pass, Pass - Giá trị biên) -> Đúng ngày hết hạn 2026-12-31, đúng chạm trần 100M (90M + 10M)
    CALL sp_xu_ly_dat_lenh('ORD-002', 'CIF000001', 10000000.00, DATE '2026-12-31',
                           v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao);
    RAISE NOTICE 'TC2 (Biên Pass,Pass)   => %, %, ID=%, %', v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao;

    -- TC3 (TH2: Pass thời hạn, Fail hạn mức) -> TGD đã chạm 100M, đặt thêm 1 VND => Hủy lệnh
    CALL sp_xu_ly_dat_lenh('ORD-003', 'CIF000001', 1.00, DATE '2026-12-14',
                           v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao);
    RAISE NOTICE 'TC3 (Pass,Fail)        => %, %, ID=%, %', v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao;

    -- TC4 (TH2: Fail thời hạn, Pass hạn mức) -> CIF000002 quá hạn 30/11/2026, còn dư 30M => Hủy lệnh
    CALL sp_xu_ly_dat_lenh('ORD-004', 'CIF000002', 10000000.00, DATE '2026-12-14',
                           v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao);
    RAISE NOTICE 'TC4 (Fail,Pass)        => %, %, ID=%, %', v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao;

    -- TC5 (TH2: Fail thời hạn, Fail hạn mức) -> CIF000002 quá hạn + vượt hạn mức 50M => Hủy lệnh
    CALL sp_xu_ly_dat_lenh('ORD-005', 'CIF000002', 40000000.00, DATE '2026-12-14',
                           v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao);
    RAISE NOTICE 'TC5 (Fail,Fail)        => %, %, ID=%, %', v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao;

    -- TC6 (Edge case: Trùng mã lệnh ORD-001) => Hủy lệnh
    CALL sp_xu_ly_dat_lenh('ORD-001', 'CIF000001', 1000000.00, DATE '2026-12-14',
                           v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao);
    RAISE NOTICE 'TC6 (Duplicate Order)  => %, %, ID=%, %', v_quyet_dinh, v_trang_thai, v_lenh_id, v_thong_bao;
END $$;

-- Kiểm tra lại trạng thái dữ liệu sau kiểm thử
SELECT cif, tgd FROM khach_hang ORDER BY cif;
SELECT id, ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh FROM lenh ORDER BY id;
```

**Kết quả mong đợi sau khi chạy bộ test:**
- `CIF000001`: có đúng 2 lệnh (`ORD-001`, `ORD-002`), `tgd = 100000000.00`.
- `CIF000002`: không có lệnh nào được tạo, `tgd = 20000000.00` (giữ nguyên).

---

## 7. Bản Ghi Quyết Định Kiến Trúc (ADR) & Phản Biện Production

### ADR-01: Chống Race Condition khi nhiều lệnh đến đồng thời trên cùng một CIF
- **Bối cảnh:** Nếu 2 request đặt lệnh cho cùng `CIF000001` (dư hạn mức 40M, mỗi lệnh 30M) chạy song song ở mức cô lập mặc định `READ COMMITTED` của PostgreSQL, cả hai đều đọc `TGD = 60M`, cùng vượt qua kiểm tra `60M + 30M <= 100M`, dẫn đến tổng thực chi lên `120M` (vi phạm hạn mức tài chính).
- **Quyết định:** Dùng **Pessimistic Row-Level Lock** (`SELECT ... FROM khach_hang WHERE cif = $1 FOR UPDATE`) ngay đầu `sp_xu_ly_dat_lenh` trước khi gọi 2 SP kiểm tra.
- **Phương án đã bác bỏ:**
  - *Transaction Isolation `SERIALIZABLE`*: Đòi hỏi client phải viết cơ chế retry khi gặp lỗi `40001 (serialization_failure)` và tăng overhead toàn cục.
  - *Khóa luôn bảng `danh_muc_hmgd`*: Gây tắc nghẽn (lock contention) cực nghiêm trọng vì hàng chục nghìn khách hàng cùng trỏ vào một dòng danh mục HMGD.
- **Đánh đổi:** Giữ lock ngắn trên đúng 1 dòng `khach_hang` trong vài mili-giây; đảm bảo tuyệt đối không bao giờ vượt hạn mức. Cần cấu hình `lock_timeout` (ví dụ `3s`) ở session/pool để tránh treo kết nối khi xảy ra nghẽn bất thường.

### ADR-02: Lưu vết Lệnh bị Hủy (Audit Trail) & Đối soát `TGD`
- **Bối cảnh:** Bảng `lenh` trong đề bài chỉ có 5 trường lõi, không lưu lệnh bị hủy. Tuy nhiên, trong hệ thống ngân hàng/tài chính thực tế (tuân thủ kiểm toán & NHNN), mọi lệnh bị từ chối đều cần truy vết lý do, thời điểm, và người thực hiện.
- **Đánh đổi & Khuyến nghị mở rộng lên Production:**
  1. **Mở rộng bảng `lenh`** thêm cột `trang_thai VARCHAR(20)` (`CREATED` / `REJECTED` / `CANCELLED`), `ly_do TEXT`, `created_at TIMESTAMPTZ`, `updated_at TIMESTAMPTZ`, `deleted_at TIMESTAMPTZ` (áp dụng Soft Delete, tuyệt đối không xóa cứng dữ liệu giao dịch).
  2. **Đối soát dữ liệu phi chuẩn hóa `khach_hang.tgd`:** Cột `tgd` là bộ đếm phi chuẩn hóa giúp kiểm tra hạn mức ở tốc độ `O(1)` thay vì chạy `SUM(gia_tri_giao_dich)` trên bảng `lenh` hàng triệu dòng. Trên production, cần có **Job đối soát cuối ngày (EOD Reconciliation)** so sánh `khach_hang.tgd` với `SUM(lenh.gia_tri_giao_dich)` (các lệnh hợp lệ trong kỳ) để phát hiện sai lệch sớm.

### ADR-03: Khóa ngoại tham chiếu `khach_hang(cif)` & Kiến trúc Phân tầng
- **Bối cảnh:** Bảng `lenh` liên kết khách hàng qua `cif` (Business Key) thay vì `khach_hang.id` (Surrogate Key).
- **Đánh giá:** PostgreSQL hỗ trợ đầy đủ `FOREIGN KEY` tới cột `UNIQUE NOT NULL` (`cif`). Vì `CIF` là mã định danh bất biến trong Core Banking, thiết kế này hợp lệ và thuận tiện truy vấn trực tiếp không cần JOIN. Tuy nhiên, bắt buộc đặt `ON UPDATE RESTRICT` để ngăn việc sửa mã `CIF` làm đứt gãy tham chiếu.
- **Tích hợp với Microservices / Spring Boot:** Khi quy mô hệ thống lớn lên, chỉ nên giữ các thao tác nguyên tử tại DB (hoặc dùng JPA/JDBC + `@Transactional` + `@Lock(LockModeType.PESSIMISTIC_WRITE)`), tránh nhồi nhét toàn bộ business logic phức tạp (thông báo, gọi Core khác, chấm điểm rủi ro) vào Stored Procedure vì khó version control, khó unit test và dễ gây bottleneck tài nguyên CPU tại Database.

---

## 8. Câu Hỏi Cần Làm Rõ Thêm Với Stakeholder (Nếu Triển Khai Thực Tế)

1. **Chu kỳ làm mới `TGD`:** `TGD` được tính lũy kế theo **ngày**, **tháng**, hay **toàn bộ thời hạn** của gói HMGD? Có cơ chế reset `TGD` về `0` khi khách hàng gia hạn hoặc đổi sang gói HMGD mới không?
2. **Nghiệp vụ hoàn/hủy lệnh sau khi đã tạo:** Khi một lệnh đã ở trạng thái `TAO_LENH` nhưng sau đó bị hủy/đảo giao dịch (reversal), hệ thống có hoàn lại hạn mức (`tgd = tgd - gia_tri_giao_dich`) không?
3. **Múi giờ cắt ngày (Cut-off Time):** `ngay_dat_lenh` lấy theo giờ server DB (`Asia/Ho_Chi_Minh`) hay ngày làm việc của Core Banking (Business Date / EOD Cut-off)?
4. **Đa tiền tệ (Multi-currency):** Toàn bộ hạn mức và lệnh đều tính bằng `VND`, hay có hỗ trợ quy đổi tỷ giá ngoại tệ tại thời điểm đặt lệnh?
