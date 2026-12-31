import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../auth/google_auth.dart';
import '../data/feed.dart';
import '../data/models.dart';
import '../data/note_store.dart';
import '../data/uploads.dart';
import '../platform/audio_player.dart';
import '../platform/file_actions.dart';
import 'dialogs.dart';
import 'formatted_text.dart';
import 'media_viewer.dart';

const quickTags = ['👍', '❤️', '🔥', '✅', '⭐', '❗'];

void showMessage(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));

void showUndo(
    BuildContext context, String text, Future<void> Function() undo) {
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(text),
      duration: const Duration(seconds: 6),
      persist: false,
      action: SnackBarAction(
        label: 'Hoàn tác',
        onPressed: () async {
          try {
            await undo();
          } catch (e) {
            messenger.showSnackBar(
                SnackBar(content: Text('Không khôi phục được: $e')));
          }
        },
      ),
    ));
}

class ItemActions {
  ItemActions(
      {required this.store,
      required this.channels,
      required this.onExpired,
      required this.onChanged});

  final NoteStore store;
  final List<Channel> Function() channels;
  final VoidCallback onExpired;

  /// Có mục đổi ở kênh khác kênh đang mở (chuyển, chuyển tiếp…).
  final VoidCallback onChanged;

  /// Chạy một thao tác và báo lỗi ra màn hình; trả về true nếu thành công.
  Future<bool> guard(
      BuildContext context, Future<void> Function() action) async {
    try {
      await action();
      return true;
    } on SignInRequired {
      onExpired();
    } catch (e) {
      if (context.mounted) showMessage(context, 'Có lỗi: $e');
    }
    return false;
  }

  Future<String> textOf(Item item) async =>
      item.truncated ? utf8.decode(await loadBytes(store, item), allowMalformed: true) : item.text;

  /// [siblings]: các mục cùng danh sách, để lướt ảnh qua lại.
  Future<void> open(BuildContext context, Item item,
      {List<Item> siblings = const []}) async {
    if (item.kind.isText) {
      String? text;
      final ok = await guard(context, () async => text = await textOf(item));
      if (!ok || !context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          content: SizedBox(
              width: 560,
              child: SelectionArea(
                  child: SingleChildScrollView(child: FormattedText(text!)))),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Đóng')),
          ],
        ),
      );
      return;
    }
    if (item.kind.isVisual) {
      var media = siblings.where((i) => i.kind.isVisual).toList();
      if (!media.any((i) => i.id == item.id)) media = [item];
      media.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      await Navigator.push(
          context,
          MaterialPageRoute<void>(
              builder: (_) => MediaViewer(
                  store: store,
                  items: media,
                  initial: media.indexWhere((i) => i.id == item.id),
                  onSave: save)));
      return;
    }
    if (item.kind.isSound) {
      await guard(
          context, () => AudioController.instance.toggle(store, item));
      return;
    }
    await openExternal(context, item);
  }

  Future<void> openExternal(BuildContext context, Item item) =>
      _transfer(context, item, (p) => openItem(store, item, p));

  Future<void> save(BuildContext context, Item item) =>
      _transfer(context, item, (p) => saveItem(store, item, p));

  Future<void> _transfer(BuildContext context, Item item,
      Future<void> Function(void Function(int)) run) async {
    final received = ValueNotifier(0);
    final messenger = ScaffoldMessenger.of(context);
    final bar = messenger.showSnackBar(SnackBar(
      duration: const Duration(days: 1),
      content: ValueListenableBuilder(
        valueListenable: received,
        builder: (_, value, _) => Text(value == 0
            ? 'Đang chuẩn bị ${item.name}…'
            : 'Đang tải ${formatSize(value)} / ${formatSize(item.size)}'),
      ),
    ));
    await guard(context,
        () => run((value) => received.value = value).whenComplete(bar.close));
  }

  Future<void> copyText(BuildContext context, List<Item> items) =>
      guard(context, () async {
        final texts = [
          for (final i in _oldestFirst(items))
            if (i.text.isNotEmpty) await textOf(i)
        ];
        if (texts.isEmpty) return;
        await Clipboard.setData(ClipboardData(text: texts.join('\n\n')));
        if (context.mounted) showMessage(context, 'Đã sao chép');
      });

  static List<Item> _oldestFirst(List<Item> items) =>
      [...items]..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  /// true nếu đã chuyển tiếp ít nhất một mục.
  Future<bool> forward(
      BuildContext context, List<Item> items, Feed feed) async {
    final target =
        await showChannelPicker(context, channels(), 'Chuyển tiếp tới');
    if (target == null || !context.mounted) return false;
    showMessage(context, 'Đang chuyển tiếp ${items.length} mục…');
    return guard(context, () async {
      // Album được sao chép vẫn là một album, nhưng là album mới.
      final albums = <String, String>{};
      for (final item in _oldestFirst(items)) {
        final album = item.albumId;
        final copy = await store.copyTo(item, target.id,
            albumId: album == null
                ? null
                : albums.putIfAbsent(album, newAlbumId));
        feed.insert(copy);
      }
      onChanged();
      if (context.mounted) {
        showMessage(context, 'Đã chuyển tiếp tới ${target.name}');
      }
    });
  }

  Future<bool> move(BuildContext context, List<Item> items, Feed feed) async {
    final from = items.first.channelId;
    final target = await showChannelPicker(context,
        channels().where((c) => c.id != from).toList(), 'Chuyển sang kênh');
    if (target == null || !context.mounted) return false;
    return guard(context, () async {
      for (final item in items) {
        await store.move(item, target.id);
        feed.remove(item.id);
      }
      onChanged();
      if (context.mounted) {
        showMessage(context, 'Đã chuyển sang ${target.name}');
      }
    });
  }

  Future<bool> delete(
          BuildContext context, List<Item> items, Feed feed) =>
      guard(context, () async {
        for (final item in items) {
          await store.delete(item.id);
          feed.remove(item.id);
        }
        onChanged();
        if (!context.mounted) return;
        showUndo(
            context,
            items.length == 1
                ? 'Đã đưa vào thùng rác'
                : 'Đã đưa ${items.length} mục vào thùng rác', () async {
          for (final item in items) {
            await store.restore(item.id);
            feed.insert(item);
          }
          onChanged();
        });
      });

  Future<void> toggleTag(
          BuildContext context, Item item, String tag, Feed feed) =>
      guard(context, () async {
        final tags = item.tags.contains(tag)
            ? item.tags.difference({tag})
            : {...item.tags, tag};
        feed.replace(await store.setTags(item, tags));
      });

  Future<void> showMenuFor(
    BuildContext context,
    Item item,
    Offset position,
    Feed feed, {
    required VoidCallback onReply,
    required VoidCallback onSelect,
    required VoidCallback onPinned,
  }) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    PopupMenuItem<String> entry(String value, IconData icon, String label) =>
        PopupMenuItem(
          value: value,
          height: 40,
          child: Row(children: [
            Icon(icon, size: 20),
            const SizedBox(width: 12),
            Flexible(child: Text(label)),
          ]),
        );
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
          position & Size.zero, Offset.zero & overlay.size),
      constraints: const BoxConstraints(minWidth: 240, maxWidth: 320),
      items: [
        PopupMenuItem(
          enabled: false,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Builder(
            builder: (context) => Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (final tag in quickTags)
                    InkResponse(
                      onTap: () => Navigator.pop(context, 'tag:$tag'),
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: item.tags.contains(tag)
                              ? Theme.of(context).colorScheme.primaryContainer
                              : null,
                        ),
                        child:
                            Text(tag,
                                style: TextStyle(
                                    fontSize: 20,
                                    // Mục "disabled" của menu làm mờ chữ.
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurface)),
                      ),
                    ),
                ]),
          ),
        ),
        entry('reply', Icons.reply, 'Trả lời'),
        entry('open', Icons.open_in_new, 'Mở'),
        if (!item.kind.isText)
          entry('save', Icons.download_outlined, saveLabel),
        if (item.text.isNotEmpty) entry('copy', Icons.copy, 'Sao chép chữ'),
        entry('pin', item.pinned ? Icons.push_pin : Icons.push_pin_outlined,
            item.pinned ? 'Bỏ ghim' : 'Ghim'),
        entry('forward', Icons.forward, 'Chuyển tiếp'),
        if (channels().length > 1)
          entry('move', Icons.drive_file_move_outline, 'Chuyển kênh'),
        entry('edit', Icons.edit_outlined,
            item.kind.isText ? 'Sửa' : 'Sửa chú thích'),
        if (!item.kind.isText)
          entry('rename', Icons.drive_file_rename_outline, 'Đổi tên'),
        entry('select', Icons.check_circle_outline, 'Chọn'),
        entry('delete', Icons.delete_outline, 'Xóa'),
      ],
    );
    if (choice == null || !context.mounted) return;
    if (choice.startsWith('tag:')) {
      return toggleTag(context, item, choice.substring(4), feed);
    }
    switch (choice) {
      case 'reply':
        onReply();
      case 'select':
        onSelect();
      case 'open':
        await (item.kind == ItemKind.file
            ? openExternal(context, item)
            : open(context, item, siblings: feed.items));
      case 'save':
        await save(context, item);
      case 'copy':
        await copyText(context, [item]);
      case 'pin':
        await guard(context, () async {
          feed.replace(await store.setPinned(item, !item.pinned));
          onPinned();
        });
      case 'forward':
        await forward(context, [item], feed);
      case 'move':
        await move(context, [item], feed);
      case 'edit':
        await _edit(context, item, feed);
      case 'rename':
        final name = await showTextDialog(context,
            title: 'Đổi tên', initial: item.name);
        if (name == null || !context.mounted) return;
        await guard(context,
            () async => feed.replace(await store.rename(item, name)));
      case 'delete':
        await delete(context, [item], feed);
        onPinned();
    }
  }

  Future<void> toggleTaskLine(
          BuildContext context, Item item, int line, Feed feed) =>
      guard(
          context,
          () async => feed.replace(
              await store.editText(item, toggleTask(item.text, line))));

  Future<void> _edit(BuildContext context, Item item, Feed feed) async {
    // Ghi chú dài: phải sửa trên toàn văn, không phải trên đoạn xem trước.
    var initial = '';
    final ok = await guard(context, () async => initial = await textOf(item));
    if (!ok || !context.mounted) return;
    final text = await showTextDialog(context,
        title: item.kind.isText ? 'Sửa ghi chú' : 'Sửa chú thích',
        initial: initial,
        multiline: true,
        allowEmpty: !item.kind.isText);
    if (text == null || !context.mounted) return;
    await guard(
        context, () async => feed.replace(await store.editText(item, text)));
  }
}

Future<void> openLink(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
    if (context.mounted) showMessage(context, 'Không mở được link này');
  }
}
