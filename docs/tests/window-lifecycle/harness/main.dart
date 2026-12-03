// The harness app's Dart side: each window keeps an animation going and says,
// twice a second, how many frames it has drawn, what lifecycle state its engine
// reports, and whether Flutter lets it draw (framesEnabled, false while the state
// is hidden). The window's name is its entrypoint argument.
import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

void main(List<String> args) {
  final name = args.isEmpty ? 'main' : args.first;
  WidgetsFlutterBinding.ensureInitialized();
  var frames = 0;
  SchedulerBinding.instance.addPersistentFrameCallback((_) => frames++);
  Timer.periodic(const Duration(milliseconds: 500), (_) {
    final binding = SchedulerBinding.instance;
    // ignore: avoid_print
    print('WINDOW $name frames=$frames state=${binding.lifecycleState?.name} '
        'drawing=${binding.framesEnabled}');
  });
  runApp(Spinner(name: name));
}

class Spinner extends StatefulWidget {
  const Spinner({super.key, required this.name});
  final String name;
  @override
  State<Spinner> createState() => _SpinnerState();
}

class _SpinnerState extends State<Spinner> with SingleTickerProviderStateMixin {
  late final AnimationController _turns =
      AnimationController(vsync: this, duration: const Duration(seconds: 1))
        ..repeat();

  @override
  void dispose() {
    _turns.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: RotationTransition(
            turns: _turns,
            child: Text(widget.name,
                style: const TextStyle(fontSize: 32, color: Color(0xFFFFFFFF))),
          ),
        ),
      );
}
