import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Interface size on TV. The box reports 2x density, so a 1080p screen is only
/// 960x540 layout units and everything looks huge. We lay out on a larger
/// virtual canvas and scale it down to fit (text stays sharp, it's vector).
class UiScale {
  static const _key = 'tv_ui_scale';
  static const defaultScale = 0.75;
  static final options = <double, String>{
    0.6: 'Small',
    0.75: 'Medium',
    0.9: 'Large',
    1.0: 'Extra large',
  };

  static final value = ValueNotifier<double>(defaultScale);

  static Future<void> load() async {
    final s = (await SharedPreferences.getInstance()).getDouble(_key);
    if (s != null && options.containsKey(s)) value.value = s;
  }

  static Future<void> set(double s) async {
    value.value = s;
    await (await SharedPreferences.getInstance()).setDouble(_key, s);
  }
}

/// Renders [child] on a canvas of `screen / scale` and shrinks it to fit.
class ScaledApp extends StatelessWidget {
  final double scale;
  final Widget child;
  const ScaledApp({super.key, required this.scale, required this.child});

  @override
  Widget build(BuildContext context) {
    if (scale == 1.0) return child;
    final mq = MediaQuery.of(context);
    final size = mq.size / scale;
    return FittedBox(
      fit: BoxFit.fill,
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: size.width,
        height: size.height,
        child: MediaQuery(
          data: mq.copyWith(
            size: size,
            padding: mq.padding / scale,
            viewPadding: mq.viewPadding / scale,
            viewInsets: mq.viewInsets / scale,
          ),
          child: child,
        ),
      ),
    );
  }
}
