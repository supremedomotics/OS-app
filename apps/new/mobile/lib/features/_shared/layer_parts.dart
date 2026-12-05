import 'package:flutter/material.dart';
import 'package:supreme_os_ui/supreme_os_ui.dart';

/// The pieces every Layer page (Devices, Device Sheet, Cameras, Camera Sheet) is made of: the frame
/// (kicker + close, title, scrolling body), the section kicker, a quiet sentence, a key/value row
/// and the drawn chevron. Moved here from the Devices layer so a second layer family does not copy
/// them; Devices behaves exactly as before.

SupremeTextStyles get layerText => SupremeTextStyles.resolve(SupremeDensity.comfortable);

Widget layerKicker(String s) => Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 4),
      child: Text(s.toUpperCase(),
          style: layerText.body.copyWith(
              fontSize: 11, letterSpacing: 2.2, color: const Color(0x66F7F4EE))),
    );

/// The layer's frame: kicker + close, title. The body scrolls.
class LayerFrame extends StatelessWidget {
  final String kicker;
  final String title;
  final String? subtitle;
  final Widget child;
  final ValueKey<String> frameKey;
  const LayerFrame(
      {super.key,
      required this.frameKey,
      required this.kicker,
      required this.title,
      required this.child,
      this.subtitle});

  @override
  Widget build(BuildContext context) => Padding(
        key: frameKey,
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                    child: Text(kicker.toUpperCase(),
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: layerText.kicker)),
                SupremeTappable(
                  key: const ValueKey('layer-close'),
                  onTap: () => Navigator.of(context).maybePop(),
                  semanticLabel: 'Close',
                  radius: 22,
                  child: const SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(child: SupremeGlyph('close', size: 22)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(title, style: layerText.pageTitle.copyWith(fontSize: 34)),
            if (subtitle != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(subtitle!,
                    style: layerText.body.copyWith(fontSize: 15, color: SupremeColorScheme.text2)),
              ),
            const SizedBox(height: 8),
            Expanded(child: child),
          ],
        ),
      );
}

Widget layerSay(String s) => Text(s, style: layerText.body.copyWith(color: SupremeColorScheme.text2));


Widget layerInfoRow(String k, String v) => Container(
      constraints: const BoxConstraints(minHeight: 48),
      decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: SupremeColorScheme.rule))),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(k, style: layerText.body.copyWith(fontSize: 15, color: SupremeColorScheme.text2)),
        Flexible(child: Text(v, textAlign: TextAlign.right, style: layerText.body.copyWith(fontSize: 15))),
      ]),
    );

class ChevronMark extends CustomPainter {
  const ChevronMark();
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0x8FF7F4EE)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
        Path()
          ..moveTo(1.5, 1.5)
          ..lineTo(size.width - 1.5, size.height / 2)
          ..lineTo(1.5, size.height - 1.5),
        p);
  }

  @override
  bool shouldRepaint(ChevronMark o) => false;
}
