# Super Note

App lưu ghi chú, link, ảnh, video và mọi loại tệp theo kiểu Telegram. Dữ liệu nằm trên
Google Drive của **một tài khoản chủ duy nhất**. Chạy trên Android, Windows, iOS, macOS và web.

## Tính năng

- **Kênh**: ghim, thư mục (tab), lưu trữ, biểu tượng, xem trước mục mới nhất, bản nháp.
- **Tin**: trả lời, ghim, biểu cảm dùng làm nhãn để lọc, sửa, xóa có hoàn tác, chọn nhiều,
  chuyển tiếp (sao chép) và chuyển kênh, album ảnh/video.
- **Định dạng**: `**đậm**`, `__nghiêng__`, `~~gạch~~`, `` `mã` ``, `||ẩn||`, khối mã, `> trích dẫn`,
  `- [ ] việc cần làm`. Phím tắt: Ctrl+B, Ctrl+I, Ctrl+Shift+X/M/P.
- **Media**: xem ảnh toàn màn hình, phát video và nhạc trong app, đổi tốc độ, ghi âm.
- **Gửi**: chọn file, kéo thả, dán ảnh bằng Ctrl+V, nút Chia sẻ từ app khác (Android).
- **Bảng đính kèm trên Android**: lưới ảnh và video của máy, chọn nhiều kèm chú thích, xem trước, lọc
  theo album, gửi dạng tệp. App xin quyền xem ảnh và video; từ chối thì vẫn dùng được bộ chọn của máy.
- **Tìm**: mọi kênh, trong một kênh, tới một ngày, kho của kênh theo từng loại.
- **Cài đặt**: sáng/tối, màu, cỡ chữ, khóa mã PIN, dung lượng Google.

Chưa có so với Telegram: hẹn giờ và nhắc nhở, xem trước link, nhãn dán, tin video tròn, vị trí,
danh bạ, chia sẻ vào app trên iOS. Những gì cần nhiều người dùng (chat, nhóm, gọi, bot) nằm ngoài
phạm vi vì app chỉ có một tài khoản.

## Cách khóa tài khoản

- App có phiên Google riêng. Thêm, xóa hay đổi tài khoản Google trên máy không ảnh hưởng.
- Sau mỗi lần đăng nhập và mỗi lần mở app, app hỏi Google email của phiên đang dùng. Khác
  `OWNER_EMAIL` thì phiên bị xóa ngay và app không mở. Bản web công khai chỉ mang `OWNER_HASH`,
  mã SHA-256 của email đó, nên trang không ghi địa chỉ ra.
- Dữ liệu nằm trong Drive của tài khoản chủ và không chia sẻ cho ai, nên chính Google chặn
  các tài khoản khác, kể cả khi có người sửa app.
- App xin quyền `drive.file`: chỉ thấy file do nó tạo, không đọc được phần còn lại của Drive.

Ai dùng được thiết bị đã đăng nhập tài khoản chủ (hoặc biết mật khẩu Google đó) thì vẫn dùng
được dữ liệu. Hãy khóa màn hình thiết bị.

## Cấu hình Google (làm một lần)

Tất cả client phải nằm trong **cùng một project**, nếu không các thiết bị sẽ không thấy file của nhau.

1. Vào <https://console.cloud.google.com>, tạo project `Super Note`.
2. **APIs & Services > Library**: bật **Google Drive API**.
3. **Google Auth Platform**: khai báo app, chọn **External**. Ở **Data Access**, thêm scope
   `.../auth/drive.file`.
4. **Audience**: bấm **Publish app**. Nếu để ở chế độ Testing, Google bắt đăng nhập lại sau mỗi 7 ngày.
5. **Clients > Create client**, tạo client cho các nền tảng cần dùng:

   | Nền tảng | Loại client | Cần điền |
   |---|---|---|
   | Windows, macOS | Desktop app | Không |
   | Android | Android | Package `com.supernote.super_note` và SHA-1 (lệnh bên dưới). Sau khi tạo, mở **Advanced settings** và bật **Custom URI scheme** |
   | iOS | iOS | Bundle ID `com.supernote.superNote` |
   | Web | Web application | **Authorized JavaScript origins**: địa chỉ host trang, và `http://localhost:8123` để thử. **Authorized redirect URIs**: địa chỉ đầy đủ của trang, có dấu `/` cuối |

   SHA-1 của khóa debug, đang dùng để ký cả bản release:

   ```powershell
   & "$env:JAVA_HOME\bin\keytool" -list -v -keystore "$env:USERPROFILE\.android\debug.keystore" -alias androiddebugkey -storepass android
   ```

6. Chép `config.example.json` thành `config.json` rồi điền email chủ và các client ID.
   `config.json` đã nằm trong `.gitignore`.

`CLIENT_SECRET_DESKTOP` được đóng vào bản Windows/macOS. Google không coi giá trị này là bí mật
với app cài trên máy, nhưng cũng không nên đăng công khai.

## Chạy và build

```powershell
flutter run -d windows --dart-define-from-file=config.json
flutter build windows --dart-define-from-file=config.json
flutter build apk --split-per-abi --dart-define-from-file=config.json
flutter build web --dart-define-from-file=config.json
```

`--split-per-abi` tạo một APK cho mỗi loại chip, nhỏ hơn nhiều so với bản gộp; điện thoại hiện nay
dùng `app-arm64-v8a-release.apk`.

Bản Android ký bằng khóa debug cho tới khi có `android/key.properties` (gồm `storeFile`,
`storePassword`, `keyAlias`, `keyPassword`; không đưa lên Git). **Cần khóa riêng trước khi phát hành
cho người khác.** Đổi khóa thì phải thêm SHA-1 mới vào client Android, và gỡ bản cũ rồi cài lại.

iOS và macOS phải build trên máy Mac (`flutter build ipa`, `flutter build macos`, cùng tham số trên).

Nhập từ Telegram (bản Windows/macOS): xuất dữ liệu bằng Telegram Desktop ở dạng JSON,
rồi vào Cài đặt > Nhập từ Telegram. Dừng giữa chừng rồi chạy lại không bị trùng.

File đã tải (ảnh, video tới 50 MB, tệp đã mở) được giữ trong thư mục đệm riêng của app,
tối đa 2 GB, tự bỏ file lâu không mở. Xem và xóa trong Cài đặt; đăng xuất cũng xóa sạch.

Không có `config.json`, app vẫn mở được ở chế độ dùng thử với dữ liệu tạm.

Kiểm tra: `flutter analyze` và `flutter test`.

## Dữ liệu trên Drive

`Super Note/` > mỗi kênh một thư mục > mỗi mục một file. Ghi chú là file `.txt`, chú thích nằm
trong phần mô tả của file. Không mã hóa: mở drive.google.com bằng tài khoản chủ là xem được.
Trả lời, ghim, nhãn và thư mục kênh nằm trong thuộc tính (`properties`) của file. Xóa trong app là đưa vào thùng rác Drive, khôi phục được trong 30 ngày.

Mỗi thiết bị giữ một bản sao danh sách kênh và tin (không gồm nội dung file) trong thư mục riêng của
app, tách theo tài khoản, nên mở app là thấy ngay. App hỏi Drive những gì đã đổi mỗi 30 giây và đọc
lại toàn bộ mỗi tuần. Đăng xuất thì bản sao bị xóa.

File bạn tự thả vào thư mục này qua trang Drive **không hiện** trong app, do giới hạn của `drive.file`.

## Giới hạn hiện tại

- Mất mạng vẫn xem được danh sách kênh, tin và file đã mở; tin gửi đi nằm chờ rồi tự gửi khi có mạng.
  Sửa, xóa, chuyển và tạo kênh thì cần có mạng.
- Web: đăng nhập được nhớ tới khi đăng xuất. Google chỉ cấp phiên khoảng 1 giờ, app tự xin phiên mới khi đang dùng và khi mở lại, miễn là trình duyệt còn đăng nhập tài khoản chủ. File đã mở được giữ
  trong trình duyệt (tối đa 1 GB) nên lần sau không tải lại; lần tải đầu gom trong bộ nhớ, không
  hợp với file rất lớn.
- Đóng app khi đang tải lên thì lần mở sau tải lại file đó từ đầu. Bản web và ảnh dán từ bộ nhớ tạm
  không tải lại được, vì app không còn đọc được file.
- Mã PIN và bản nháp chỉ nằm trên từng thiết bị. Mã PIN che màn hình, không mã hóa dữ liệu.
- Thay đổi từ thiết bị khác hiện ra sau tối đa khoảng 30 giây.

## Mã nguồn

- `lib/auth/`: đăng nhập và khóa tài khoản chủ (`session.dart`)
- `lib/data/`: Drive (`drive_store.dart`), bản sao trên máy (`cached_store.dart`), dữ liệu thử,
  phân trang, hàng đợi gửi (`uploads.dart`)
- `lib/platform/`: chọn, mở, lưu file theo nền tảng
- `lib/ui/`: giao diện
- `packages/flutter_secure_storage_windows/`: lưu phiên bằng DPAPI, thay cho bản gốc vốn đòi
  thành phần ATL của Visual Studio
