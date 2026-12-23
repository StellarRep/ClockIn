import 'package:flutter/material.dart';
import '../core/theme/app_colors.dart';

String shortAddress(String address) => address.length <= 11
    ? address
    : '${address.substring(0, 6)}…${address.substring(address.length - 5)}';

class StellarHeader extends StatelessWidget implements PreferredSizeWidget {
  const StellarHeader(this.title, {super.key});
  final String title;

  @override
  Size get preferredSize => const Size.fromHeight(64);

  @override
  Widget build(BuildContext context) => AppBar(
    toolbarHeight: 64,
    title: title == 'ClockIn'
        ? const Row(
            children: [
              Icon(Icons.bolt_rounded, color: AppColors.primary),
              Flexible(child: FittedBox(child: Text('ClockIn'))),
            ],
          )
        : FittedBox(fit: BoxFit.scaleDown, child: Text(title)),
    actions: [
      Container(
        margin: const EdgeInsets.only(right: 16),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: AppColors.onPrimaryContainer,
          borderRadius: BorderRadius.circular(24),
        ),
        child: const Text(
          'Stellar Testnet',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.primary,
          ),
        ),
      ),
    ],
  );
}

class StellarPanel extends StatelessWidget {
  const StellarPanel({
    super.key,
    required this.title,
    required this.description,
    this.action,
  });
  final String title;
  final String description;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      gradient: const LinearGradient(
        colors: [Color(0xff063849), AppColors.primaryContainer],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
      borderRadius: BorderRadius.circular(22),
    ),
    clipBehavior: Clip.antiAlias,
    child: CustomPaint(
      painter: const _OrbitPainter(),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              description,
              style: const TextStyle(color: Colors.white, height: 1.5),
            ),
            if (action != null) ...[
              const SizedBox(height: 18),
              FilledButtonTheme(
                data: FilledButtonThemeData(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: AppColors.primary,
                    minimumSize: const Size(0, 48),
                    textStyle: Theme.of(context).textTheme.titleMedium,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
                child: action!,
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class _OrbitPainter extends CustomPainter {
  const _OrbitPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * .91, size.height * .23);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..color = Colors.white.withValues(alpha: .18);
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(-.4);
    for (final r in [66.0, 96.0, 131.0]) {
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: r * 2, height: r * 1.15),
        line,
      );
    }
    canvas.drawCircle(
      const Offset(96, 0),
      6,
      Paint()..color = const Color(0xffffcc57),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OrbitPainter oldDelegate) => false;
}
