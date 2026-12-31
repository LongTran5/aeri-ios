# Aeri for iPhone (Native SwiftUI iOS App)

Ứng dụng **Aeri** bản địa viết thuần **Swift / SwiftUI** (iOS 17.0+, không phải web, không phụ thuộc thư viện ngoài), hoạt động hoàn toàn độc lập trên iPhone và kết nối hai chiều với **Aeri Desktop** trên PC qua giao thức **Aeri Link** (giống **Spotify Connect**).

---

## Tính năng nổi bật
- **100% Độc lập trên iPhone (không cần bật PC):** Sáng dậy mở app lên là nghe nhạc ngay trực tiếp từ YouTube Music (`AVPlayer` phát nền mượt, Màn hình khóa, Control Center, Dynamic Island, AirPods, AirPlay).
- **Đăng nhập Google an toàn (WKWebView + iOS Keychain):** Đồng bộ trọn bộ **Playlist** (bao gồm cả các playlist bạn đã chuyển từ Spotify trên Aeri PC) và **Nhạc đã thích**.
- **Nghe Offline thật sự (không cần mạng, không cần PC):** Tải từng bài hoặc **Tải Offline cả Playlist** lưu thẳng file `.m4a` + ảnh bìa + lời bài hát đồng bộ vào bộ nhớ iPhone.
- **Aeri Link hai chiều (Spotify Connect với PC):**
  - Tự động quét tìm máy tính đang mở Aeri qua mạng nội bộ (`_aeri._tcp.`), ghép đôi 1 lần bằng mã 6 số (SRP-6a + ChaCha20-Poly1305).
  - **Đang nghe PC → chạm "Chuyển sang iPhone"**: PC tự dừng, chuyển nguyên hàng đợi + đúng giây đang phát sang loa iPhone.
  - **Đang nghe iPhone → chạm "Chuyển sang PC"**: iPhone tự dừng, trả hàng đợi + đúng giây về loa máy tính phát tiếp.
  - Điều khiển chéo hai chiều (Play/Pause, chuyển bài, tua, âm lượng, hàng đợi, thêm bài).
- **Lời bài hát Karaoke đồng bộ & 6 chủ đề Aeri:** Tự cuộn theo từng dòng (LRCLib), chạm vào dòng lời để tua ngay, 6 theme (Aeri Classic, Apple Music, Pure OLED, Midnight Glass, Warm Vinyl, Light Frost).
- **Thông báo & Cập nhật tự động trong app:** Tự kiểm tra GitHub Releases khi mở app, hiện banner thông báo phiên bản mới + ghi chú phát hành, bấm 1 chạm mở thẳng nguồn **SideStore / AltStore (`apps.json`)** để cập nhật mà giữ nguyên toàn bộ nhạc Offline & đăng nhập.

---

## Cách tạo file `Aeri-iOS.ipa` từ Windows (MIỄN PHÍ, KHÔNG CẦN MÁY MAC)

Vì Apple chỉ cho phép biên dịch file `.ipa` trên macOS/Xcode, dự án đã cấu hình sẵn **GitHub Actions chạy trên `macos-15` miễn phí**:

1. Tạo một repository mới (chọn **Public**) trên GitHub, ví dụ `aeri-ios`.
2. Trên Windows, nhấp đúp [scripts/push-to-github.bat](file:///C:/Users/Admin/.gemini/antigravity/scratch/aeri-ios/scripts/push-to-github.bat) và dán đường link repo GitHub của bạn vào.
3. Đợi ~2 phút trên GitHub tab **Actions**: GitHub sẽ tự chạy kiểm thử mật mã Aeri Link (`AeriTests`), biên dịch `Aeri-iOS.ipa`, phát hành ở mục **Releases** và tự động cập nhật file **`apps.json`** (nguồn SideStore/AltStore).

---

## Cách cài lên iPhone & Bật tự động cập nhật (bằng SideStore — khuyến nghị)

Apple không cho phép cài file `.apk` như Android mà dùng file **`.ipa`**. Cách tốt nhất, miễn phí 100% và **tự gia hạn + tự cập nhật trực tiếp trên iPhone** là dùng **[SideStore](https://sidestore.io/)**:

1. Cài **SideStore** lên iPhone theo hướng dẫn trang chủ [sidestore.io](https://sidestore.io) *(chỉ cần cắm cáp máy tính 1 lần duy nhất lúc cài SideStore; sau đó SideStore tự làm mới chứng chỉ 7 ngày trên Wi-Fi mà không cần PC nữa)*.
2. Mở **SideStore** trên iPhone → sang tab **Sources** → bấm **`+`** → dán link file `apps.json` của repo bạn:
   ```
   https://raw.githubusercontent.com/<TEN_GITHUB_CUA_BAN>/aeri-ios/main/apps.json
   ```
3. Nhấn **Install** bên cạnh **Aeri**.
4. Mở **Aeri** trên iPhone:
   - Vào **Cài đặt → Cập nhật tự động** → nhập `<TEN_GITHUB_CUA_BAN>/aeri-ios` → bật **Tự động kiểm tra cập nhật khi mở app**. Từ giờ mỗi khi có bản Release mới, Aeri sẽ hiện banner thông báo ngay đầu màn hình giống bản PC!
   - Vào **Cài đặt → Đăng nhập Google** để lấy toàn bộ Playlist từ tài khoản của bạn.
   - Khi muốn nối với PC: trên Aeri Desktop bật **Settings › Connections › Aeri Link → Pair phone**, rồi trên Aeri iPhone bấm nút thiết bị góc trên → chọn tên PC → nhập mã 6 số là xong!
