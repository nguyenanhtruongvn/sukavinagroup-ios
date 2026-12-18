# Tự dò màn hình iOS (dùng cho mọi app)

Bộ công cụ tự mở app iOS trên iPhone ảo iOS 17, 18, 26, 27 (iOS 16: chỉ kiểm tra mở app), tự bấm qua các tab, nút và vài dòng đầu của mỗi danh sách, rồi báo lỗi nếu app văng. Công cụ **không có kịch bản riêng cho từng màn hình**, nên app khác hoặc tính năng mới, giao diện mới đều được dò mà không phải viết thêm code.

## An toàn: chỉ xem, không thay đổi dữ liệu

- Không gõ chữ vào app, trừ form đăng nhập.
- Không bấm nút có nhãn như gửi, lưu, xóa, duyệt, từ chối, đặt, mua, thanh toán, tham gia, đăng xuất… Danh sách đầy đủ nằm ở `dangerAnywhere` và `dangerAtStart` trong `UITests/AutoCrawlTests.swift`.
- Không bấm công tắc, thanh trượt, ô nhập, đường link, và nút không có nhãn.
- Mỗi app có thể thêm từ cấm riêng qua `forbidden`, ví dụ `Đặt món|Tăng ca`.

## Trong "Test ios 16, 17, 18, 26, 27"

Workflow `ios-ui-crash-walk.yml` chạy bộ dò này **ngay sau kịch bản có sẵn** (CrashWalkTests, nếu app có) trên cùng iPhone ảo, kể cả khi kịch bản lỗi.

- **Thiết bị:** mỗi đời iOS dùng iPhone **màn hình nhỏ nhất mà đời iOS đó còn hỗ trợ** (cỡ iPhone 8 / SE, 375×667 điểm), tự chọn theo máy ảo có trên GitHub. Tên máy được ghi ở đầu phần kết quả của từng đời iOS.
- **Sáng và tối:** bộ dò chạy 2 lượt, lượt đầu giao diện sáng, lượt sau giao diện tối. iOS 18 dùng thêm cỡ chữ lớn nhất ở cả 2 lượt.
- **Lỗi hiển thị:** trên mỗi màn hình mới, bộ dò kiểm tra chữ/nút bị cắt ở mép màn hình (chỗ không cuộn được), chữ đè lên chữ, và chữ gần như không nhìn thấy (độ tương phản với nền dưới 1,3:1, hay gặp khi đổi sang giao diện tối). Các lỗi này hiện thành cảnh báo trong trang kết quả lượt chạy, không làm job đỏ; văng và treo mới làm job đỏ.
- Mỗi màn hình được cuộn thêm `scroll-pages` trang để tìm cả nút nằm dưới. App bị treo (không phản hồi 3 lần liên tiếp) cũng tính là lỗi. `crawl_minutes` là số phút cho mỗi lượt; đặt 0 khi chạy tay để bỏ phần dò.

Chép file workflow này sang repository khác cũng được: app được tự nhận diện, kịch bản riêng là tùy chọn, tài khoản thử lấy từ secret `TEST_LOGIN_USER` / `TEST_LOGIN_PASSWORD`, từ cấm riêng đặt ở biến `CRAWL_FORBIDDEN`.

## Dùng cho một app khác

1. Trong repository của app, vào **Settings → Secrets and variables → Actions** và thêm tài khoản thử: `TEST_USER`, `TEST_PASSWORD`. Bỏ qua bước này nếu app không cần đăng nhập.
2. Tạo file `.github/workflows/do-man-hinh.yml`:

```yaml
name: Tự dò màn hình iOS
on: workflow_dispatch
jobs:
  crawl:
    uses: nguyenanhtruongvn/sukavinagroup-ios/.github/workflows/ios-auto-crawl.yml@main
    with:
      project: MyApp/MyApp.xcodeproj      # hoặc MyApp.xcworkspace (CocoaPods)
      scheme: MyApp
      # forbidden: 'Đặt món|Tăng ca'      # từ cấm riêng của app (không bắt buộc)
      # ios_versions: '27,26,18,17,16'
      # upload_screenshots: true          # chỉ bật khi repository là private
    secrets:
      login_user: ${{ secrets.TEST_USER }}
      login_password: ${{ secrets.TEST_PASSWORD }}
```

3. Vào **Actions → Tự dò màn hình iOS → Run workflow**.

## Đọc kết quả

Mỗi job "Crawl iOS …" in từng bước, ví dụ `CRAWL: step 12 Trang chủ › Xem bảng công`. Khi app văng, log có dòng `CRAWL: CRASH after step N: <đường đi tới chỗ văng>` kèm nội dung crash report. Cuối log có dòng tổng kết: số lần bấm, số màn hình đã mở, và các nút đã bỏ qua vì từ cấm.

## Tùy chọn

| Tùy chọn | Mặc định | Ý nghĩa |
|---|---|---|
| `project`, `scheme` | (bắt buộc) | Project/workspace và scheme build ra app |
| `configuration` | `Debug` | Cấu hình build |
| `ios_versions` | `27,26,18,17,16` | Các đời iOS cần dò (16 chỉ kiểm tra mở app) |
| `forbidden` | | Nhãn không bao giờ bấm, cách nhau bằng `\|` |
| `max_steps` | 250 | Số lần bấm tối đa cho mỗi đời iOS |
| `max_depth` | 4 | Số màn hình đi sâu tối đa tính từ mỗi tab |
| `minutes` | 30 | Thời gian dò tối đa cho mỗi đời iOS |
| `upload_screenshots` | `false` | Lưu ảnh chụp màn hình thành artifact |
