import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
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
import 'app_icons.dart';
import 'dialogs.dart';
import 'formatted_text.dart';
import 'media_viewer.dart';
import 'tg_widgets.dart';
import 'tg_effects.dart';
import 'tg_metrics.dart';
import 'tg_motion.dart';

const quickTags = ['👍', '❤️', '🔥', '✅', '⭐', '❗'];

/// Thanh báo nổi phía trên ô nhập hoặc thanh điều hướng, không che chúng.
SnackBar _bulletin(BuildContext context, Widget content,
    {SnackBarAction? action, Duration time = const Duration(seconds: 3)}) {
  final width = MediaQuery.sizeOf(context).width;
  final side = width > 640 ? (width - 440) / 2 : 8.0;
  return SnackBar(
    content: content,
    action: action,
    duration: time,
    persist: false,
    behavior: SnackBarBehavior.floating,
    backgroundColor: const Color(0xF0273240),
    elevation: 2,
    margin: EdgeInsets.fromLTRB(side, 0, side, tg.composer + 16),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );
}

Widget _words(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Text(text,
        style: const TextStyle(fontSize: 14.5, color: Colors.white)));

void showMessage(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(_bulletin(context, _words(text)),
          snackBarAnimationStyle: Motion.bulletin);

void showUndo(
    BuildContext context, String text, Future<void> Function() undo) {
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
        _bulletin(
          context,
          Row(children: [
            const UndoCountdown(seconds: 5),
            const SizedBox(width: 14),
            Expanded(child: _words(text)),
          ]),
          time: const Duration(seconds: 5),
          action: SnackBarAction(
            label: 'Hoàn tác',
            textColor: const Color(0xFF7FC4F5),
            onPressed: () async {
              try {
                await undo();
              } catch (e) {
                if (context.mounted) {
                  showMessage(context, 'Không khôi phục được: $e');
                }
              }
            },
          ),
        ),
        snackBarAnimationStyle: Motion.bulletin);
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

  /// Mục mới nhất của các kênh này có thể đã đổi (xóa, chuyển, chuyển tiếp…).
  final void Function(Set<String> channelIds) onChanged;

  /// Các lần sửa cùng một mục chạy lần lượt, để lần sau thấy kết quả lần trước.
  final _queues = <String, Future<void>>{};

  Future<void> _queued(String id, Future<void> Function() run) {
    final next = (_queues[id] ?? Future<void>.value()).then((_) => run());
    late final Future<void> tail;
    tail = next.catchError((Object _) {}).whenComplete(() {
      if (identical(_queues[id], tail)) _queues.remove(id);
    });
    _queues[id] = tail;
    return next;
  }

  /// Làm từng mục, vài mục cùng lúc. Trả về những mục đã xong; mục lỗi được báo
  /// ra màn hình.
  Future<List<Item>> _each(BuildContext context, List<Item> items, String label,
      Future<void> Function(Item) action,
      {int parallel = 5}) async {
    final done = <Item>[], waiting = [...items];
    final count = ValueNotifier(0);
    final errors = <Object>[];
    final bar = items.length <= parallel
        ? null
        : (ScaffoldMessenger.of(context)..hideCurrentSnackBar())
            .showSnackBar(SnackBar(
            duration: const Duration(days: 1),
            content: ValueListenableBuilder(
                valueListenable: count,
                builder: (_, n, _) => Text('$label $n/${items.length}…')),
          ));
    Future<void> worker() async {
      while (waiting.isNotEmpty) {
        final item = waiting.removeAt(0);
        try {
          await action(item);
          done.add(item);
        } catch (e) {
          errors.add(e);
          // Hết phiên thì các mục còn lại cũng sẽ lỗi.
          if (e is SignInRequired) waiting.clear();
        }
        count.value++;
      }
    }

    await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
    bar?.close();
    if (errors.any((e) => e is SignInRequired)) {
      onExpired();
    } else if (errors.isNotEmpty && context.mounted) {
      showMessage(
          context,
          items.length == 1
              ? 'Có lỗi: ${errors.first}'
              : '${errors.length}/${items.length} mục không làm được, '
                  'các mục khác đã xong. ${errors.first}');
    }
    return done;
  }

  /// Chạy một thao tác và báo lỗi ra màn hình; trả về true nếu thành công.
  Future<bool> guard(
      BuildContext context, Future<void> Function() action) async {
    try {
      await action();
      return true;
    } on SignInRequired {
      onExpired();
    } on EditProblem catch (e) {
      if (context.mounted) showMessage(context, e.message);
    } catch (e) {
      if (context.mounted) showMessage(context, 'Có lỗi: $e');
    }
    return false;
  }

  Future<String> textOf(Item item) async =>
      item.truncated ? utf8.decode(await loadBytes(store, item), allowMalformed: true) : item.text;

  /// [siblings]: các mục cùng danh sách, để lướt ảnh qua lại.
  Future<void> open(BuildContext context, Item item,
      {List<Item> siblings = const [], String scope = 'chat'}) async {
    if (item.kind.isText) {
      String? text;
      final ok = await guard(context, () async => text = await textOf(item));
      if (!ok || !context.mounted) return;
      await showTgDialog<void>(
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
          PageRouteBuilder<void>(
              opaque: false,
              transitionDuration: Motion.move,
              reverseTransitionDuration: Motion.move,
              transitionsBuilder: (_, animation, _, child) =>
                  FadeTransition(opacity: animation, child: child),
              pageBuilder: (_, _, _) => MediaViewer(
                  scope: scope,
                  store: store,
                  items: media,
                  initial: media.indexWhere((i) => i.id == item.id),
                  onSave: save)));
      return;
    }
    if (item.kind.isSound) {
      await guard(
          context,
          () => AudioController.instance
              .toggle(store, item, siblings: siblings));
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

  /// true nếu mọi mục đã được chuyển tiếp.
  Future<bool> forward(
      BuildContext context, List<Item> items, Feed feed) async {
    final target =
        await showChannelPicker(context, channels(), 'Chuyển tiếp tới');
    if (target == null || !context.mounted) return false;
    // Album được sao chép vẫn là một album, nhưng là album mới.
    final albums = <String, String>{};
    // Lần lượt từng mục, vì giờ tạo của bản sao quyết định thứ tự tin.
    final done = await _each(
        context, _oldestFirst(items), 'Đang chuyển tiếp', parallel: 1,
        (item) async {
      final album = item.albumId;
      feed.insert(await store.copyTo(item, target.id,
          albumId:
              album == null ? null : albums.putIfAbsent(album, newAlbumId)));
    });
    if (done.isNotEmpty) onChanged({target.id});
    if (done.length < items.length) return false;
    if (context.mounted) {
      showMessage(context, 'Đã chuyển tiếp tới ${target.name}');
    }
    return true;
  }

  Future<bool> move(BuildContext context, List<Item> items, Feed feed) async {
    final from = items.first.channelId;
    final target = await showChannelPicker(context,
        channels().where((c) => c.id != from).toList(), 'Chuyển sang kênh');
    if (target == null || !context.mounted) return false;
    final done = await _each(context, items, 'Đang chuyển', (item) async {
      await store.move(item, target.id);
      feed.remove(item.id);
    });
    if (done.isNotEmpty) onChanged({from, target.id});
    if (done.length < items.length) return false;
    if (context.mounted) showMessage(context, 'Đã chuyển sang ${target.name}');
    return true;
  }

  Future<bool> delete(
      BuildContext context, List<Item> items, Feed feed) async {
    final ids = {for (final i in items) i.channelId};
    final done = await _each(context, items, 'Đang xóa', (item) async {
      await store.delete(item.id);
      feed.remove(item.id);
    });
    if (done.isNotEmpty) onChanged(ids);
    if (done.length < items.length) return false;
    if (!context.mounted) return true;
    showUndo(
        context,
        items.length == 1
            ? 'Đã đưa vào thùng rác'
            : 'Đã đưa ${items.length} mục vào thùng rác', () async {
      for (final group in items.slices(5)) {
        await Future.wait([
          for (final item in group)
            store.restore(item.id).then((_) => feed.insert(item))
        ]);
      }
      onChanged(ids);
    });
    return true;
  }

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
    final choice = await showTgMenu(
      context,
      position,
      reactions: quickTags,
      active: item.tags,
      [
        const TgMenuEntry('reply', AppIcons.arrowBendUpLeft, 'Trả lời'),
        TgMenuEntry('edit', AppIcons.pencilSimple,
            item.kind.isText ? 'Sửa' : 'Sửa chú thích'),
        TgMenuEntry(
            'pin',
            item.pinned ? AppIcons.pushPinFill : AppIcons.pushPin,
            item.pinned ? 'Bỏ ghim' : 'Ghim'),
        if (item.text.isNotEmpty)
          const TgMenuEntry('copy', AppIcons.copy, 'Sao chép chữ'),
        const TgMenuEntry('open', AppIcons.arrowSquareOut, 'Mở'),
        if (!item.kind.isText) ...[
          TgMenuEntry('save', AppIcons.downloadSimple, saveLabel),
          const TgMenuEntry(
              'rename', AppIcons.textbox, 'Đổi tên'),
        ],
        const TgMenuEntry(
            'forward', AppIcons.arrowBendUpRight, 'Chuyển tiếp'),
        if (channels().length > 1)
          const TgMenuEntry(
              'move', AppIcons.folderSimplePlus, 'Chuyển kênh'),
        const TgMenuEntry('delete', AppIcons.trash, 'Xóa'),
        const TgMenuEntry('select', AppIcons.checkCircle, 'Chọn'),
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
        await edit(context, item, feed);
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

  /// Bản trên kho của những ghi chú đang có dấu tick chờ lưu, và số lần chờ.
  final _ticking = <String, (Item, int)>{};

  Future<Item> _latest(Item item, Feed feed) async {
    final latest = await store.item(item.id, fresh: true);
    if (latest != null) return latest;
    feed.remove(item.id);
    throw const EditProblem('Mục này đã bị xóa ở nơi khác.');
  }

  Future<void> toggleTaskLine(
      BuildContext context, Item item, int line, Feed feed) {
    final text = toggleTask(item.text, line);
    final target = text.split('\n')[line];
    final (base, count) = _ticking[item.id] ?? (item, 0);
    _ticking[item.id] = (base, count + 1);
    // Hiện dấu tick ngay, lưu sau.
    feed.replace(item.withText(text));
    return guard(
        context,
        () => _queued(item.id, () async {
              var saved = _ticking[item.id]!.$1;
              try {
                saved = await _latest(item, feed);
                final next = saved.truncated
                    ? null
                    : applyTask(saved.text, line, target);
                if (next == null) {
                  throw const EditProblem(
                      'Ghi chú vừa được sửa ở nơi khác, hãy tick lại.');
                }
                if (next != saved.text) {
                  saved = await store.editText(saved, next);
                }
              } finally {
                final left = _ticking[item.id]!.$2 - 1;
                if (left > 0) {
                  _ticking[item.id] = (saved, left);
                } else {
                  _ticking.remove(item.id);
                  // Lưu lỗi thì dấu tick trở về như trên kho.
                  feed.replace(saved);
                }
              }
            }));
  }

  Future<void> edit(BuildContext context, Item item, Feed feed) async {
    // Ghi chú dài: phải sửa trên toàn văn, không phải trên đoạn xem trước.
    var base = item;
    var initial = '';
    final ok = await guard(context, () async {
      base = await _latest(item, feed);
      initial = await textOf(base);
    });
    if (!ok || !context.mounted) return;
    final text = await showTextDialog(context,
        title: item.kind.isText ? 'Sửa ghi chú' : 'Sửa chú thích',
        initial: initial,
        multiline: true,
        allowEmpty: !item.kind.isText);
    if (text == null || !context.mounted) return;
    await guard(
        context,
        () => _queued(item.id, () async {
              final latest = await _latest(item, feed);
              var next = text;
              if (!latest.sameTextAs(base)) {
                final theirs = await textOf(latest);
                if (!context.mounted) return;
                switch (await _askConflict(context)) {
                  case _Conflict.mine:
                    break;
                  case _Conflict.both:
                    next = '$text\n\n———\n$theirs';
                  case _Conflict.theirs || null:
                    return feed.replace(latest);
                }
              }
              feed.replace(await store.editText(latest, next));
            }));
  }

  static Future<_Conflict?> _askConflict(BuildContext context) => showTgDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('Nội dung này vừa được sửa ở nơi khác'),
          content: const Text(
              'Giữ cả hai: bản của bạn ở trên, bản kia ở dưới.'),
          actions: [
            for (final (value, label) in const [
              (_Conflict.theirs, 'Bỏ bản của tôi'),
              (_Conflict.mine, 'Ghi đè bản kia'),
            ])
              TextButton(
                  onPressed: () => Navigator.pop(context, value),
                  child: Text(label)),
            FilledButton(
                onPressed: () => Navigator.pop(context, _Conflict.both),
                child: const Text('Giữ cả hai')),
          ],
        ),
      );
}

enum _Conflict { mine, both, theirs }

class EditProblem implements Exception {
  const EditProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

Future<void> openLink(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
    if (context.mounted) showMessage(context, 'Không mở được link này');
  }
}
