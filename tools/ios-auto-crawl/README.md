# Tự dò màn hình iOS (dùng cho mọi app)

Bộ công cụ tự mở app iOS trên iPhone ảo iOS 17, 18, 26, 27 (iOS 16: chỉ kiểm tra mở app), tự bấm qua các tab, nút và vài dòng đầu của mỗi danh sách, rồi báo lỗi nếu app văng. Công cụ **không có kịch bản riêng cho từng màn hình**, nên app khác hoặc tính năng mới, giao diện mới đều được dò mà không phải viết thêm code.

## An toàn: chỉ xem, không thay đổi dữ liệu

- Chỉ gõ vào form đăng nhập và ô tìm kiếm (gõ 1 chữ rồi xóa; tìm kiếm chỉ đọc dữ liệu). Bánh xe chọn (giờ, ngày) được xoay 1 nấc; không có gì được gửi đi.
- Không bấm nút có nhãn như gửi, lưu, xóa, duyệt, từ chối, đặt, mua, thanh toán, tham gia, đăng xuất… Danh sách đầy đủ nằm ở `dangerAnywhere` và `dangerAtStart` trong `UITests/AutoCrawlTests.swift`.
- Không bấm công tắc, thanh trượt, ô nhập khác, đường link, và nút không có nhãn.
- Mỗi app có thể thêm từ cấm riêng qua `forbidden`, ví dụ `Đặt món|Tăng ca`.

## Trong "Test ios 16, 17, 18, 26, 27"

Workflow `ios-ui-crash-walk.yml` chạy bộ dò này **ngay sau kịch bản có sẵn** (CrashWalkTests, nếu app có) trên cùng iPhone ảo, kể cả khi kịch bản lỗi.

- **Thiết bị:** mỗi đời iOS dùng iPhone **màn hình nhỏ nhất mà đời iOS đó còn hỗ trợ** (cỡ iPhone 8 / SE, 375×667 điểm), tự chọn theo máy ảo có trên GitHub. Tên máy được ghi ở đầu phần kết quả của từng đời iOS.
- **Sáng và tối:** bộ dò chạy 2 lượt, lượt đầu giao diện sáng, lượt sau giao diện tối. iOS 18 dùng thêm cỡ chữ lớn nhất ở cả 2 lượt.
- **Lỗi hiển thị:** trên mỗi màn hình mới, bộ dò kiểm tra chữ/nút bị cắt ở mép màn hình (chỗ không cuộn được), chữ đè lên chữ, và chữ gần như không nhìn thấy (độ tương phản với nền dưới 1,3:1, hay gặp khi đổi sang giao diện tối). Các lỗi này hiện thành cảnh báo trong trang kết quả lượt chạy, không làm job đỏ; văng và treo mới làm job đỏ.
- Mỗi màn hình được cuộn thêm `scroll-pages` trang để tìm cả nút nằm dưới. App bị treo (không phản hồi 3 lần liên tiếp) cũng tính là lỗi. Mỗi lượt dò tối đa 30 phút (chế độ "Chỉ phần thay đổi" tự rút ngắn theo phần bị ảnh hưởng).

### Tự đọc mã nguồn, không phải khai báo gì

- **Thông tin build** (project, scheme, bundle id, tên app, widget…) được dò **một lần** ở job "Xcode 27 simulator app" rồi chuyển cho các job khác.
- **Các tab và màn hình của từng tab** được đọc từ mã Swift (`source_map.py`): `.tabItem`, `Tab("…")`, `tabBarItem` của UIKit. Mỗi kiểu, hàm, biến của app được nối với những gì nó dùng, nên biết một dòng code thay đổi hiện ra ở tab nào.
- **Màn hình chỉ mở bằng launch argument** (màn hình xem trước như `-UITestOnlineMeetingPreview`) được tìm trong mã nguồn và trong UI test có sẵn; bộ dò mở và dò cả các màn hình đó. Bộ dò còn xoay bánh xe chọn, gõ thử ô tìm kiếm, xoay ngang màn hình, đưa app ra nền và báo khi app tự đăng xuất, nên phủ được những gì kịch bản cố định (CrashWalkTests) làm.
- **Chế độ "Chỉ phần thay đổi"** (`scope.py`): so với lượt gần nhất đạt trên mọi đời iOS, lấy các dòng đã đổi, tìm khai báo chứa chúng rồi chỉ dò các tab và màn hình xem trước hiện ra phần đó. Code dùng chung cả app (khởi động, đăng nhập, phiên, model), code không tab nào dùng, cấu hình project, chuỗi, thư viện và chính bộ công cụ → chạy toàn bộ. Chỉ đổi widget → chỉ build và mở app. Chỉ đổi chú thích, tài liệu, workflow khác → không chạy. `.github/ios-test-areas.json` không còn cần; nếu có thì vẫn dùng để bỏ qua hoặc ép tab cho một số tệp.

### Chỉ hỏi một lần

- **Nút cấm bấm**: lần chạy đầu phải điền ô *Nút cấm bấm* trên form Run workflow (các nút đổi dữ liệu mà tên không nói rõ, ví dụ `Món chay|Tăng ca`; ghi `-` nếu không có). Câu trả lời được lưu vào `.github/ios-autotest.json` (một commit trên nhánh), các lần sau không hỏi lại; điền lại ô đó để thay. Trang kết quả lần đầu có gợi ý các nút đọc được trong mã nguồn.
- **Tài khoản đăng nhập thử**: 2 secrets `TEST_LOGIN_USER` và `TEST_LOGIN_PASSWORD` (không để trong tệp vì repository có thể công khai). Để trống nếu app không cần đăng nhập. Nếu app hiện form đăng nhập mà chưa có secrets, lượt chạy báo lỗi "App cần đăng nhập" một lần; thêm secrets là xong. App có form đăng nhập nhưng muốn chỉ dò phần chưa đăng nhập: ghi `"no_login": true` trong `.github/ios-autotest.json`.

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
