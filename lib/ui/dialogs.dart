import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/note_store.dart';
import 'app_icons.dart';
import 'tg_motion.dart';

const channelEmojis = [
  '📁', '💼', '🏠', '🧾', '📚', '🖼️', '🎬', '🎵', '💡', '❤️', //
  '✈️', '🏥', '🎓', '💻', '🔑', '🛒', '⚽', '🍜', '🚗', '⭐',
  '💬', '📝', '🔥', '💸', '📈', '📉', '✅', '❌', '🎯', '🔖',
];

Future<({String name, String emoji})?> showChannelDialog(BuildContext context,
    {Channel? channel, String noun = 'kênh'}) {
  final name = TextEditingController(text: channel?.name);
  var emoji = channel?.emoji ?? channelEmojis.first;
  return showTgDialog(
    context: context,
    builder: (context) => StatefulBuilder(builder: (context, setState) {
      void submit() {
        final value = name.text.trim();
        if (value.isNotEmpty) {
          Navigator.pop(context, (name: value, emoji: emoji));
        }
      }

      return AlertDialog(
        title: Text(channel == null
            ? '${noun[0].toUpperCase()}${noun.substring(1)} mới'
            : 'Sửa $noun'),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: name,
                autofocus: true,
                maxLength: 80,
                decoration: InputDecoration(labelText: 'Tên $noun'),
                onSubmitted: (_) => submit(),
              ),
              Wrap(children: [
                for (final e in channelEmojis)
                  IconButton(
                    isSelected: e == emoji,
                    style: e == emoji
                        ? IconButton.styleFrom(
                            backgroundColor: Theme.of(context)
                                .colorScheme
                                .primaryContainer)
                        : null,
                    onPressed: () => setState(() => emoji = e),
                    icon: Text(e, style: const TextStyle(fontSize: 20)),
                  ),
              ]),
            ]),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Hủy')),
          FilledButton(onPressed: submit, child: const Text('Lưu')),
        ],
      );
    }),
  );
}

Future<String?> showTextDialog(BuildContext context,
    {required String title,
    required String initial,
    bool multiline = false,
    bool allowEmpty = false}) {
  final controller = TextEditingController(text: initial);
  return showTgDialog(
    context: context,
    builder: (context) {
      void submit() {
        final value = controller.text.trim();
        if (value.isNotEmpty || allowEmpty) Navigator.pop(context, value);
      }

      return AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 480,
          child: TextField(
            controller: controller,
            autofocus: true,
            minLines: multiline ? 3 : 1,
            maxLines: multiline ? 12 : 1,
            onSubmitted: multiline ? null : (_) => submit(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Hủy')),
          FilledButton(onPressed: submit, child: const Text('Lưu')),
        ],
      );
    },
  );
}

Future<bool> confirm(BuildContext context,
        {required String title,
        required String message,
        required String action}) async =>
    await showTgDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Hủy')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action)),
        ],
      ),
    ) ??
    false;

/// Trả về chú thích, hoặc null nếu hủy.
Future<String?> showSendDialog(
    BuildContext context, List<UploadSource> sources) {
  final caption = TextEditingController();
  return showTgDialog(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Gửi ${sources.length} tệp'),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: ListView(shrinkWrap: true, children: [
              for (final s in sources)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(kindIcon(s.effectiveKind)),
                  title: Text(s.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Text(formatSize(s.size)),
                ),
            ]),
          ),
          TextField(
            controller: caption,
            autofocus: true,
            decoration:
                const InputDecoration(labelText: 'Chú thích (không bắt buộc)'),
            onSubmitted: (v) => Navigator.pop(context, v.trim()),
          ),
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('Hủy')),
        FilledButton(
            onPressed: () => Navigator.pop(context, caption.text.trim()),
            child: const Text('Gửi')),
      ],
    ),
  );
}

/// Chọn các thư mục chứa kênh; trả về null nếu hủy.
Future<Set<String>?> showFolderDialog(
    BuildContext context, Channel channel, Set<String> all) {
  final selected = {...channel.folders};
  final folders = {...all, ...selected};
  final input = TextEditingController();
  return showTgDialog(
    context: context,
    builder: (context) => StatefulBuilder(builder: (context, setState) {
      void add() {
        final name = input.text.trim();
        if (name.isEmpty) return;
        setState(() {
          folders.add(name);
          selected.add(name);
          input.clear();
        });
      }

      return AlertDialog(
        title: Text('Thư mục của "${channel.name}"'),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final f in folders)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(f),
                  value: selected.contains(f),
                  onChanged: (on) => setState(
                      () => on! ? selected.add(f) : selected.remove(f)),
                ),
              TextField(
                controller: input,
                // Tên nằm trong property của Drive, tối đa 124 byte.
                maxLength: 24,
                decoration: InputDecoration(
                  labelText: 'Thư mục mới',
                  suffixIcon: IconButton(
                      tooltip: 'Thêm',
                      onPressed: add,
                      icon: const Icon(AppIcons.plus)),
                ),
                onSubmitted: (_) => add(),
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Hủy')),
          FilledButton(
              onPressed: () {
                add();
                Navigator.pop(context, selected);
              },
              child: const Text('Lưu')),
        ],
      );
    }),
  );
}

Future<Channel?> showChannelPicker(
        BuildContext context, List<Channel> channels, String title) =>
    showTgDialog(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          for (final c in channels)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, c),
              child: Text([
                for (final parent in channels)
                  if (parent.id == c.parentId) '${parent.emoji}  ${parent.name} › ',
                '${c.emoji}  ${c.name}'
              ].join()),
            ),
        ],
      ),
    );

IconData kindIcon(ItemKind kind) => switch (kind) {
      ItemKind.photo => AppIcons.image,
      ItemKind.video => AppIcons.filmStrip,
      ItemKind.audio => AppIcons.musicNote,
      ItemKind.voice => AppIcons.microphone,
      ItemKind.file => AppIcons.file,
      ItemKind.link => AppIcons.linkSimple,
      ItemKind.note => AppIcons.note,
    };
