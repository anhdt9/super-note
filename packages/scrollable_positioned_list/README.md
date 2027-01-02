Bản sao của `scrollable_positioned_list` 0.3.8 (giấy phép BSD, xem LICENSE), sửa
hai chỗ để khung chat mượt:

- `itemKey` và `indexOfKey`: dòng được nhận ra theo mã của tin thay vì số thứ tự,
  nên thêm hay xóa một tin không dựng lại mọi dòng khác.
- `cacheScreens`: số màn hình dựng sẵn mỗi phía, bản gốc luôn là 2.
