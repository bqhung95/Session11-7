-- 1. Khởi tạo cấu trúc bảng
CREATE TABLE s11.tai_khoan (
       id VARCHAR(10) PRIMARY KEY,
       ten_tai_khoan VARCHAR(100) NOT NULL,
       so_du DECIMAL(15,2) NOT NULL DEFAULT 0 CHECK (so_du >= 0), -- Ràng buộc không âm
       trang_thai VARCHAR(20) DEFAULT 'ACTIVE'
);

CREATE TABLE s11.giao_dich (
       id SERIAL PRIMARY KEY,
       tk_gui VARCHAR(10) REFERENCES s11.tai_khoan(id),
       tk_nhan VARCHAR(10) REFERENCES s11.tai_khoan(id),
       so_tien DECIMAL(15,2),
       thoi_gian TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
       trang_thai VARCHAR(20)
);

CREATE TABLE s11.ve_phim (
         id SERIAL PRIMARY KEY,
         suat_chieu_id VARCHAR(10),
         ten_phim VARCHAR(100),
         so_luong_con INT NOT NULL CHECK (so_luong_con >= 0),
         gia_ve DECIMAL(10,2)
);


CREATE TABLE s11.lich_su_gd (
        id SERIAL PRIMARY KEY,
        tai_khoan_id VARCHAR(10) REFERENCES s11.tai_khoan(id),
        loai_gd VARCHAR(50),
        so_tien DECIMAL(15,2),
        mo_ta TEXT,
        thoi_gian TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
-- 2. Nạp dữ liệu mẫu
INSERT INTO s11.tai_khoan (id, ten_tai_khoan, so_du, trang_thai) VALUES
        ('TK001', 'Nguyen Van A', 5000000, 'ACTIVE'),
        ('TK002', 'Tran Thi B', 3000000, 'ACTIVE'),
        ('TK003', 'Le Van C', 1000000, 'LOCKED'),
        ('TK004', 'Phạm Thị Dung', 3000000, 'ACTIVE'),
        ('TK005', 'Hoàng Văn Em', 0, 'ACTIVE');  -- Hết tiền

INSERT INTO s11.ve_phim (suat_chieu_id, ten_phim, so_luong_con, gia_ve) VALUES
    ('SC003', 'The Batman', 1, 85000);

/*Giải thích theo tính Atomicity (Tính nguyên tử):

Atomicity yêu cầu một transaction phải được thực hiện toàn bộ hoặc không thực hiện gì cả (all-or-nothing)

Vấn đề: Hai câu lệnh này được thực thi như các câu lệnh riêng lẻ, không nằm trong một transaction. Do đó:

Lệnh 1 thành công → thay đổi được ghi xuống database ngay lập tức (auto-commit)

Lệnh 2 thất bại → không có cơ chế hoàn tác (rollback) lệnh 1

Hậu quả: Database ở trạng thái không nhất quán (inconsistent state) - tổng số tiền trước và sau giao dịch không bằng nhau.

2. Tại sao ràng buộc CHECK (so_du >= 0) cực kỳ quan trọng?
Ràng buộc CHECK (so_du >= 0) đóng vai trò như lớp bảo vệ cuối cùng, đặc biệt quan trọng vì:
a) Ngăn chặn số dư âm - phát hiện sớm mất mát dữ liệu
b) Đảm bảo tính toàn vẹn dữ liệu ngay cả khi transaction không được dùng*/
CREATE OR REPLACE FUNCTION sp_transfer_money(
    p_from VARCHAR,
    p_to VARCHAR,
    p_amount DECIMAL
) RETURNS TEXT LANGUAGE plpgsql AS $$
DECLARE
    v_status_from VARCHAR;
    v_status_to VARCHAR;
    v_balance_from DECIMAL;
BEGIN
    -- Bắt đầu transaction
    BEGIN
        -- 1. Khóa cả hai tài khoản để ngăn truy cập song song
        PERFORM * FROM s11.tai_khoan WHERE id = p_from FOR UPDATE;
        PERFORM * FROM s11.tai_khoan WHERE id = p_to FOR UPDATE;

        -- 2. Lấy thông tin tài khoản nguồn
        SELECT trang_thai, so_du INTO v_status_from, v_balance_from
        FROM s11.tai_khoan WHERE id = p_from;

        -- 3. Kiểm tra tài khoản nguồn có hoạt động không
        IF v_status_from != 'ACTIVE' THEN
            RAISE EXCEPTION 'Tài khoản nguồn % đang bị khóa! Trạng thái: %', p_from, v_status_from;
        END IF;

        -- 4. Kiểm tra tài khoản đích có tồn tại không
        IF NOT EXISTS (SELECT 1 FROM s11.tai_khoan WHERE id = p_to) THEN
            RAISE EXCEPTION 'Tài khoản đích % không tồn tại!', p_to;
        END IF;

        -- 5. Lấy trạng thái tài khoản đích
        SELECT trang_thai INTO v_status_to FROM s11.tai_khoan WHERE id = p_to;

        -- 6. Kiểm tra tài khoản đích có hoạt động không
        IF v_status_to != 'ACTIVE' THEN
            RAISE EXCEPTION 'Tài khoản đích % đang bị khóa! Trạng thái: %', p_to, v_status_to;
        END IF;

        -- 7. Kiểm tra số tiền hợp lệ
        IF p_amount <= 0 THEN
            RAISE EXCEPTION 'Số tiền chuyển phải lớn hơn 0! Số tiền: %', p_amount;
        END IF;

        -- 8. Kiểm tra số dư đủ để chuyển
        IF v_balance_from < p_amount THEN
            RAISE EXCEPTION 'Số dư không đủ! Tài khoản %: %, Cần chuyển: %',
                p_from, v_balance_from, p_amount;
        END IF;

        -- 9. Thực hiện trừ tiền tài khoản nguồn
        UPDATE s11.tai_khoan
        SET so_du = so_du - p_amount
        WHERE id = p_from;

        -- 10. Thực hiện cộng tiền tài khoản đích
        UPDATE s11.tai_khoan
        SET so_du = so_du + p_amount
        WHERE id = p_to;

        -- 11. Ghi log giao dịch thành công
        INSERT INTO s11.giao_dich (tk_gui, tk_nhan, so_tien, thoi_gian, trang_thai)
        VALUES (p_from, p_to, p_amount, CURRENT_TIMESTAMP, 'COMPLETED');

        -- 12. Commit tự động khi function kết thúc
        RETURN format('Giao dịch thành công! Đã chuyển %s từ tài khoản %s sang %s',
                      p_amount, p_from, p_to);

    EXCEPTION
        -- Xử lý các lỗi và rollback
        WHEN OTHERS THEN
            -- Ghi log lỗi vào bảng giao_dich (nếu có thể)
            BEGIN
                INSERT INTO s11.giao_dich (tk_gui, tk_nhan, so_tien, thoi_gian, trang_thai)
                VALUES (p_from, p_to, p_amount, CURRENT_TIMESTAMP,
                        format('FAILED: %s', SQLERRM));
            EXCEPTION
                WHEN OTHERS THEN
                -- Bỏ qua lỗi ghi log nếu không thể ghi
            END;

            -- Rollback toàn bộ transaction
            RETURN format('Lỗi giao dịch: %s', SQLERRM);
    END;
END;
$$;

/*PHẦN 3: ISOLATION LEVELS - CUỘC CHIẾN BÁN VÉ (CONCURRENCY)*/
--- Session 1:
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;

-- Bước 2: Đọc số lượng vé còn lại
SELECT so_luong_con FROM s11.ve_phim WHERE suat_chieu_id = 'SC003';
-- Kết quả: 1

-- Bước 4: (Chạy sau khi SESSION 2 đã COMMIT)
-- Giả sử ứng dụng kiểm tra: if (so_luong_con > 0) thì mua
UPDATE s11.ve_phim
SET so_luong_con = so_luong_con - 1
WHERE suat_chieu_id = 'SC003';

-- Bước 5: COMMIT
COMMIT;

-- Kiểm tra kết quả cuối
SELECT * FROM s11.ve_phim WHERE suat_chieu_id = 'SC003';

---- Session 2
BEGIN;
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;

UPDATE s11.ve_phim
SET so_luong_con = so_luong_con - 1
WHERE suat_chieu_id = 'SC003';

COMMIT;

-- Kiểm tra sau khi commit
SELECT * FROM s11.ve_phim WHERE suat_chieu_id = 'SC003';
-- Kết quả: so_luong_con = 0

/*Đây là Lost Update (Cập nhật bị mất) kết hợp với Non-repeatable Read:

Non-repeatable Read: Session 1 đọc giá trị 1 lần đầu, nhưng lần đọc sau (nếu có) sẽ thấy 0

Lost Update: Session 1 ghi đè lên cập nhật của Session 2 vì nó dựa trên snapshot cũ

Tại sao READ COMMITTED gây ra lỗi?

READ COMMITTED chỉ ngăn Dirty Read (đọc dữ liệu chưa commit)

Không ngăn Non-repeatable Read và Lost Update

Mỗi câu lệnh UPDATE đều nhìn thấy dữ liệu đã commit mới nhất, nhưng logic kiểm tra ở ứng dụng dùng giá trị đã đọc từ trước*/

/*Bài 3.2: Khắc phục bằng REPEATABLE READ hoặc SELECT FOR UPDATE*/

------Reset dữ liệu
UPDATE s11.ve_phim SET so_luong_con = 1 WHERE id = 1;

---- Session 1
BEGIN;

-- Khóa hàng ngay khi đọc
SELECT so_luong_con FROM s11.ve_phim
WHERE suat_chieu_id = 'SC003'
    FOR UPDATE;  -- 🔒 Khóa hàng có id=1
-- Kết quả: 1

-- Kiểm tra và cập nhật
UPDATE s11.ve_phim
SET so_luong_con = so_luong_con - 1
WHERE suat_chieu_id = 'SC003';

COMMIT;

---- Session 2

BEGIN;

-- Lệnh này sẽ BỊ CHỜ cho đến khi Session 1 COMMIT
SELECT so_luong_con FROM s11.ve_phim
WHERE suat_chieu_id = 'SC003'
    FOR UPDATE;  -- ⏳ Đang chờ Session 1...

-- Sau khi Session 1 commit, tiếp tục:
-- so_luong_con bây giờ là 0

-- Kiểm tra: nếu so_luong_con = 0 thì không mua được
UPDATE s11.ve_phim
SET so_luong_con = so_luong_con - 1
WHERE suat_chieu_id = 'SC003' AND so_luong_con > 0;
-- Không có hàng nào được cập nhật

COMMIT;

/*Tại sao FOR UPDATE lại là giải pháp tối ưu hơn trong môi trường có tần suất mua vé cực cao?*/
-----Vì

/*1. Xử lý queue tự nhiên (FIFO)
Khi 1000 người cùng mua 1 vé duy nhất:

text
Người 1: SELECT FOR UPDATE → Được khóa → Mua thành công → Commit
Người 2: SELECT FOR UPDATE → Chờ (tự động xếp queue)
Người 3: SELECT FOR UPDATE → Chờ
...
Người 1000: SELECT FOR UPDATE → Chờ

Sau khi Người 1 commit:
Người 2: Được khóa → Thấy hết vé → Không mua được → Commit
Người 3: Được khóa → Thấy hết vé → Không mua được → Commit
...
Ưu điểm: Không cần xây dựng queue riêng, database làm thay!*/

/*2. Tránh hiện tượng "thừa vé ảo" (Phantom Read)
sql
--  Không có FOR UPDATE (có thể bán quá vé)
-- Phiên 1: Đọc còn 1 vé
-- Phiên 2: Đọc còn 1 vé (vì chưa khóa)
-- Phiên 1: Bán 1 vé (còn 0)
-- Phiên 2: Bán 1 vé (còn -1) → OVERBOOKING!

-- ✅ Có FOR UPDATE
-- Phiên 1: SELECT FOR UPDATE → Khóa hàng
-- Phiên 2: SELECT FOR UPDATE → Chờ
-- Phiên 1: Bán 1 vé → Commit → Giải phóng khóa
-- Phiên 2: Được khóa → Thấy còn 0 → Không bán → AN TOÀN*/

----Không bao giờ bán quá số lượng vé

/*PHẦN 4: SAVEPOINT - XỬ LÝ LỖI TỪNG PHẦN
Bài 4.1: Nghiệp vụ "Chuyển tiền & Mua vé" Viết một giao dịch phức tạp thực hiện các bước sau:

Bắt đầu Transaction.
Trừ phí duy trì tài khoản (5.000đ).
Tạo SAVEPOINT after_fee.
Thực hiện mua vé xem phim (160.000đ cho 2 vé).
Nếu không đủ tiền mua vé hoặc hết vé: ROLLBACK TO after_fee (Nghĩa là: Vé không mua được nhưng phí ngân hàng vẫn phải trừ).
COMMIT.*/








