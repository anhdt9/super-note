import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:super_note/ui/formatted_text.dart';

void main() {
  for (final scale in [.8, 1.0, 1.5]) {
    testWidgets('giờ gửi không đè lên chữ khi cỡ chữ là $scale', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: const Material(
            child: Align(
              alignment: Alignment.topLeft,
              child: FormattedText('Mua sữa',
                  trailing: Text('12:35', style: TextStyle(fontSize: 12))),
            ),
          ),
        ),
      ));
      final time = find.text('12:35', skipOffstage: false);
      final width = tester.getSize(time.last).width;
      final single = (TextPainter(
              text: TextSpan(
                  text: 'Mua sữa',
                  style: DefaultTextStyle.of(
                          tester.element(find.byType(FormattedText)))
                      .style),
              textScaler: TextScaler.linear(scale),
              textDirection: TextDirection.ltr)
            ..layout())
          .width;
      expect(tester.getSize(find.byType(FormattedText)).width,
          closeTo(single + 8 + width, 1));
    });
  }
}
