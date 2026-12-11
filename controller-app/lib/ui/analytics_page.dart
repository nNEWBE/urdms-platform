import 'dart:async';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../core/api.dart';
import 'admin_pages.dart' show ServerPage;
import 'kit.dart';
import 'theme.dart';
import 'widgets.dart';

/// Series colours, readable in light and dark: teal, blue, amber, violet, rose, slate.
List<Color> chartColors(BuildContext context) => context.isDark
    ? const [Color(0xFF2DD4BF), Color(0xFF60A5FA), Color(0xFFFBBF24), Color(0xFFA78BFA), Color(0xFFFB7185), Color(0xFF94A3B8)]
    : const [Color(0xFF0F766E), Color(0xFF2563EB), Color(0xFFD97706), Color(0xFF7C3AED), Color(0xFFE11D48), Color(0xFF64748B)];

/// Analytics: how the labs are used. Everything comes from /api/analytics (server-side history) plus the live state.
class AnalyticsPage extends StatefulWidget {
  const AnalyticsPage({super.key});

  @override
  State<AnalyticsPage> createState() => _AnalyticsPageState();
}

class _AnalyticsPageState extends State<AnalyticsPage> {
  int _days = 7;
  int _tab = 0;
  Map<String, dynamic>? _d;
  Object? _err;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _load();
    _t = Timer.periodic(const Duration(seconds: 30), (_) => _load());
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await Api.I.get('/api/analytics?days=$_days');
      if (mounted) setState(() { _d = Map<String, dynamic>.from(r as Map); _err = null; });
    } catch (e) {
      if (mounted) setState(() => _err = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final admin = Api.I.isAdmin;
    final header = PageHeader(
      'Analytics',
      subtitle: 'Usage across your labs, updated live',
      actions: [
        if (admin) AppTabs(labels: const ['Usage', 'Server'], index: _tab, onChanged: (i) => setState(() => _tab = i)),
        if (_tab == 0)
          AppTabs(
            labels: const ['24 h', '7 days', '30 days'],
            index: _days == 1 ? 0 : (_days == 7 ? 1 : 2),
            onChanged: (i) {
              setState(() { _days = const [1, 7, 30][i]; _d = null; });
              _load();
            },
          ),
      ],
    );
    if (_tab == 1 && admin) {
      return Column(children: [
        Padding(padding: EdgeInsets.fromLTRB(pagePadding(context).left, pagePadding(context).top, pagePadding(context).right, 0), child: header),
        const Expanded(child: ServerPage()),
      ]);
    }
    final d = _d;
    return ListView(padding: pagePadding(context), children: [
      header,
      if (_err != null && d == null)
        EmptyState(Icons.error_outline, '$_err')
      else if (d == null)
        const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))
      else
        _Body(d: d, days: _days),
    ]);
  }
}

class _Body extends StatelessWidget {
  final Map<String, dynamic> d;
  final int days;
  const _Body({required this.d, required this.days});

  List<Map<String, dynamic>> _list(String k) => [for (final e in (d[k] as List? ?? [])) Map<String, dynamic>.from(e as Map)];

  @override
  Widget build(BuildContext context) {
    final now = Map<String, dynamic>.from(d['now'] as Map);
    final labs = _list('labs');
    final apps = _list('apps');
    final dayRows = _list('days');
    final timeline = _list('timeline');
    final modes = Map<String, dynamic>.from(d['sessionModes'] as Map? ?? {});
    final cmds = Map<String, dynamic>.from(d['commands'] as Map? ?? {});
    final reqs = Map<String, dynamic>.from(d['requests'] as Map? ?? {});
    final totalHours = labs.fold<double>(0, (s, l) => s + (l['hours'] as num).toDouble());
    final sessions = dayRows.fold<int>(0, (s, r) => s + (r['sessions'] as num).toInt());
    final alerts = dayRows.fold<int>(0, (s, r) => s + (r['alerts'] as num).toInt());
    final p = context.pal;

    return LayoutBuilder(builder: (context, c) {
      final two = c.maxWidth >= 900;
      final w2 = two ? (c.maxWidth - 14) / 2 : c.maxWidth;
      final kcols = c.maxWidth >= 900 ? 4 : 2;
      final kw = (c.maxWidth - (kcols - 1) * 12) / kcols;
      final range = days == 1 ? 'last 24 h' : 'last $days days';

      Widget kpi(int i, String label, num value, IconData icon, Color color, {String? sub}) => SizedBox(
            width: kw,
            child: FadeSlideIn(delay: FadeSlideIn.stagger(i, stepMs: 60), child: _Kpi(label: label, value: value, icon: icon, color: color, sub: sub)),
          );

      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 12, runSpacing: 12, children: [
          kpi(0, 'Online now', now['online'] as num, Icons.wifi_rounded, p.success, sub: 'of ${now['total']} PCs'),
          kpi(1, 'PC-hours online', totalHours.ceil(), Icons.schedule_rounded, p.info, sub: range),
          kpi(2, 'Remote sessions', sessions, Icons.cast_connected_rounded, p.accent, sub: range),
          kpi(3, 'Alerts', alerts, Icons.warning_amber_rounded, p.danger, sub: '${now['alerts']} active now'),
        ]),
        const SizedBox(height: 14),
        Wrap(spacing: 14, runSpacing: 14, children: [
          SizedBox(width: c.maxWidth, child: _Panel(title: 'PCs online over time', subtitle: timeline.length < 2 ? 'Collecting data… a point is added every minute' : null, child: _OnlineChart(rows: timeline))),
          SizedBox(width: w2, child: _Panel(title: 'PC-hours online per day', child: _DayBars(rows: dayRows, key_: 'onlineHours', unit: 'h'))),
          SizedBox(width: w2, child: _Panel(title: 'Sessions and alerts per day', child: _SessionsAlerts(rows: dayRows))),
          SizedBox(
              width: w2,
              child: _Panel(
                  title: 'Usage by lab',
                  subtitle: 'Share of PC-hours online, $range',
                  child: _Donut(items: [for (final l in labs) (l['lab'].toString(), (l['hours'] as num).toDouble())], unit: 'h', center: hoursText(totalHours)))),
          SizedBox(
              width: w2,
              child: _Panel(
                  title: 'Fleet right now',
                  child: _Donut(items: [
                    ('Online', ((now['online'] as num) - (now['alerts'] as num)).clamp(0, 9999).toDouble()),
                    ('Alert', (now['alerts'] as num).toDouble()),
                    ('Offline', (now['offline'] as num).toDouble()),
                  ], unit: ' PCs', center: '${now['online']}/${now['total']}', fixedColors: [p.success, p.danger, context.cs.outline]))),
          SizedBox(width: w2, child: _Panel(title: 'Top apps', subtitle: 'Foreground time across all PCs, $range', child: _HBars(items: [for (final a in apps) (a['app'].toString(), (a['hours'] as num).toDouble())], unit: 'h'))),
          SizedBox(
              width: w2,
              child: _Panel(
                  title: 'How people connect',
                  subtitle: 'Remote sessions by type, $range',
                  child: _Donut(items: [for (final e in modes.entries) (_cap(e.key), (e.value as num).toDouble())], unit: '', center: '$sessions'))),
          SizedBox(width: w2, child: _Panel(title: 'Labs', child: _LabTable(labs: labs))),
          SizedBox(width: w2, child: _Panel(title: 'Commands sent', subtitle: range, child: _HBars(items: [for (final e in cmds.entries) (e.key.replaceAll('_', ' '), (e.value as num).toDouble())], unit: '', decimals: 0))),
          if (Api.I.isOperator)
            SizedBox(width: w2, child: _Panel(title: 'Software requests', child: _Donut(items: [for (final e in reqs.entries) (_cap(e.key), (e.value as num).toDouble())], unit: '', center: '${reqs.values.fold<num>(0, (a, b) => a + (b as num))}'))),
        ]),
        const SizedBox(height: 24),
      ]);
    });
  }
}

/// Hours as people read them: minutes below one hour.
String hoursText(double h) => h < 1 ? '${(h * 60).round()} min' : '${h.toStringAsFixed(h < 10 ? 1 : 0)} h';

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1).toLowerCase();

class _Kpi extends StatelessWidget {
  final String label;
  final num value;
  final IconData icon;
  final Color color;
  final String? sub;
  const _Kpi({required this.label, required this.value, required this.icon, required this.color, this.sub});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(gradient: cardGradient(context), borderRadius: BorderRadius.circular(Radii.lg), border: Border.all(color: context.line)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(label, style: context.tt.bodySmall, overflow: TextOverflow.ellipsis)),
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(Radii.sm)),
            child: Icon(icon, size: 16, color: color),
          ),
        ]),
        const SizedBox(height: 10),
        AnimatedCount(value.toInt(), style: context.tt.headlineMedium?.copyWith(height: 1.1)),
        if (sub != null) ...[const SizedBox(height: 4), Text(sub!, style: context.tt.bodySmall)],
      ]),
    );
  }
}

class _Panel extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget child;
  const _Panel({required this.title, this.subtitle, required this.child});

  @override
  Widget build(BuildContext context) => AppCard(title: title, description: subtitle, padding: const EdgeInsets.fromLTRB(16, 16, 16, 14), child: child);
}

class _Empty extends StatelessWidget {
  final double height;
  const _Empty({this.height = 180});

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        child: Center(child: Text('No data yet for this range.', style: context.tt.bodySmall)),
      );
}

TextStyle _axis(BuildContext c) => c.tt.labelSmall!.copyWith(color: c.cs.outline);

LineTouchTooltipData _lineTip(BuildContext context, String Function(LineBarSpot) fmt) => LineTouchTooltipData(
      getTooltipColor: (_) => context.cs.primary,
      tooltipBorderRadius: BorderRadius.circular(Radii.md),
      getTooltipItems: (spots) => [
        for (final s in spots) LineTooltipItem(fmt(s), TextStyle(color: context.cs.onPrimary, fontWeight: FontWeight.w600, fontSize: 12.5)),
      ],
    );

class _OnlineChart extends StatelessWidget {
  final List<Map<String, dynamic>> rows;
  const _OnlineChart({required this.rows});

  @override
  Widget build(BuildContext context) {
    if (rows.length < 2) return const _Empty();
    final col = chartColors(context);
    final times = [for (final r in rows) DateTime.parse(r['t'].toString()).toLocal()];
    final online = [for (var i = 0; i < rows.length; i++) FlSpot(i.toDouble(), (rows[i]['online'] as num).toDouble())];
    final total = [for (var i = 0; i < rows.length; i++) FlSpot(i.toDouble(), (rows[i]['total'] as num).toDouble())];
    final maxY = rows.fold<double>(1, (m, r) => math.max(m, (r['total'] as num).toDouble()));
    final span = times.last.difference(times.first);
    String lbl(DateTime t) {
      String two(int n) => n.toString().padLeft(2, '0');
      return span.inHours > 30 ? '${t.month}/${t.day} ${two(t.hour)}h' : '${two(t.hour)}:${two(t.minute)}';
    }

    return SizedBox(
      height: 230,
      child: LineChart(
        LineChartData(
          minY: 0,
          maxY: (maxY * 1.15).ceilToDouble(),
          gridData: FlGridData(
            drawVerticalLine: false,
            horizontalInterval: math.max(1, (maxY / 4).ceilToDouble()),
            getDrawingHorizontalLine: (_) => FlLine(color: context.line, strokeWidth: 1, dashArray: [3, 4]),
          ),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 28, interval: math.max(1, (maxY / 4).ceilToDouble()), getTitlesWidget: (v, m) => v == m.max ? const SizedBox() : Text(v.toInt().toString(), style: _axis(context)))),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 26,
                interval: math.max(1, (rows.length / 5).floorToDouble()),
                getTitlesWidget: (v, m) => v.toInt() < times.length
                    ? Padding(padding: const EdgeInsets.only(top: 8), child: Text(lbl(times[v.toInt()]), style: _axis(context)))
                    : const SizedBox(),
              ),
            ),
          ),
          lineTouchData: LineTouchData(
            touchTooltipData: _lineTip(context, (s) => s.barIndex == 0 ? '${lbl(times[s.x.toInt()])}  ·  ${s.y.toStringAsFixed(s.y % 1 == 0 ? 0 : 1)} online' : ''),
          ),
          lineBarsData: [
            LineChartBarData(
              spots: online,
              isCurved: true,
              curveSmoothness: 0.2,
              color: col[0],
              barWidth: 2.5,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [col[0].withValues(alpha: 0.28), col[0].withValues(alpha: 0.0)]),
              ),
            ),
            LineChartBarData(spots: total, color: context.cs.outline.withValues(alpha: 0.6), barWidth: 1.5, dashArray: [5, 5], dotData: const FlDotData(show: false)),
          ],
        ),
        duration: kSlow,
      ),
    );
  }
}

class _DayBars extends StatelessWidget {
  final List<Map<String, dynamic>> rows;
  final String key_, unit;
  const _DayBars({required this.rows, required this.key_, required this.unit});

  @override
  Widget build(BuildContext context) {
    if (rows.every((r) => (r[key_] as num) == 0)) return const _Empty();
    final col = chartColors(context)[0];
    final maxY = rows.fold<double>(1, (m, r) => math.max(m, (r[key_] as num).toDouble()));
    return SizedBox(
      height: 200,
      child: BarChart(
        BarChartData(
          maxY: maxY * 1.2,
          gridData: FlGridData(drawVerticalLine: false, getDrawingHorizontalLine: (_) => FlLine(color: context.line, strokeWidth: 1, dashArray: [3, 4])),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 32, getTitlesWidget: (v, m) => v == m.max ? const SizedBox() : Text(v.round().toString(), style: _axis(context)))),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 24,
                getTitlesWidget: (v, m) {
                  final i = v.toInt();
                  if (i < 0 || i >= rows.length) return const SizedBox();
                  if (rows.length > 10 && i % 5 != 0) return const SizedBox();
                  final dt = DateTime.parse(rows[i]['day'].toString());
                  return Padding(padding: const EdgeInsets.only(top: 6), child: Text(rows.length > 10 ? '${dt.month}/${dt.day}' : _wd[dt.weekday - 1], style: _axis(context)));
                },
              ),
            ),
          ),
          barTouchData: BarTouchData(
            touchTooltipData: BarTouchTooltipData(
              getTooltipColor: (_) => context.cs.primary,
              tooltipBorderRadius: BorderRadius.circular(Radii.md),
              getTooltipItem: (g, gi, rod, ri) =>
                  BarTooltipItem('${rows[gi]['day']}\n${hoursText(rod.toY)}', TextStyle(color: context.cs.onPrimary, fontWeight: FontWeight.w600, fontSize: 12)),
            ),
          ),
          barGroups: [
            for (var i = 0; i < rows.length; i++)
              BarChartGroupData(x: i, barRods: [
                BarChartRodData(
                  toY: (rows[i][key_] as num).toDouble(),
                  color: col,
                  width: rows.length > 10 ? 6 : 18,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                ),
              ]),
          ],
        ),
        duration: kSlow,
      ),
    );
  }
}

const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

class _SessionsAlerts extends StatelessWidget {
  final List<Map<String, dynamic>> rows;
  const _SessionsAlerts({required this.rows});

  @override
  Widget build(BuildContext context) {
    if (rows.every((r) => (r['sessions'] as num) == 0 && (r['alerts'] as num) == 0)) return const _Empty();
    final col = chartColors(context);
    final maxY = rows.fold<double>(1, (m, r) => math.max(m, math.max((r['sessions'] as num).toDouble(), (r['alerts'] as num).toDouble())));
    return Column(children: [
      SizedBox(
        height: 190,
        child: BarChart(
          BarChartData(
            maxY: maxY * 1.25,
            gridData: FlGridData(drawVerticalLine: false, getDrawingHorizontalLine: (_) => FlLine(color: context.line, strokeWidth: 1, dashArray: [3, 4])),
            borderData: FlBorderData(show: false),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(),
              rightTitles: const AxisTitles(),
              leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 28, getTitlesWidget: (v, m) => v == m.max ? const SizedBox() : Text(v.round().toString(), style: _axis(context)))),
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 24,
                  getTitlesWidget: (v, m) {
                    final i = v.toInt();
                    if (i < 0 || i >= rows.length || (rows.length > 10 && i % 5 != 0)) return const SizedBox();
                    final dt = DateTime.parse(rows[i]['day'].toString());
                    return Padding(padding: const EdgeInsets.only(top: 6), child: Text(rows.length > 10 ? '${dt.month}/${dt.day}' : _wd[dt.weekday - 1], style: _axis(context)));
                  },
                ),
              ),
            ),
            barTouchData: BarTouchData(
              touchTooltipData: BarTouchTooltipData(
                getTooltipColor: (_) => context.cs.primary,
                tooltipBorderRadius: BorderRadius.circular(Radii.md),
                getTooltipItem: (g, gi, rod, ri) => BarTooltipItem(
                    '${rows[gi]['day']}\n${ri == 0 ? 'Sessions' : 'Alerts'}: ${rod.toY.round()}', TextStyle(color: context.cs.onPrimary, fontWeight: FontWeight.w600, fontSize: 12)),
              ),
            ),
            barGroups: [
              for (var i = 0; i < rows.length; i++)
                BarChartGroupData(x: i, barsSpace: 3, barRods: [
                  BarChartRodData(toY: (rows[i]['sessions'] as num).toDouble(), color: col[1], width: rows.length > 10 ? 4 : 10, borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
                  BarChartRodData(toY: (rows[i]['alerts'] as num).toDouble(), color: col[4], width: rows.length > 10 ? 4 : 10, borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
                ]),
            ],
          ),
          duration: kSlow,
        ),
      ),
      const SizedBox(height: 10),
      Row(children: [_Dot(col[1], 'Sessions'), const SizedBox(width: 16), _Dot(col[4], 'Alerts')]),
    ]);
  }
}

class _Dot extends StatelessWidget {
  final Color color;
  final String label;
  const _Dot(this.color, this.label);

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 9, height: 9, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 6),
        Text(label, style: context.tt.bodySmall),
      ]);
}

/// Donut with a touch/hover highlight and a legend; the centre shows the total or the hovered slice.
class _Donut extends StatefulWidget {
  final List<(String, double)> items;
  final String unit, center;
  final List<Color>? fixedColors;
  const _Donut({required this.items, required this.unit, required this.center, this.fixedColors});

  @override
  State<_Donut> createState() => _DonutState();
}

class _DonutState extends State<_Donut> {
  int _hot = -1;

  @override
  Widget build(BuildContext context) {
    final items = widget.items.where((e) => e.$2 > 0).toList();
    if (items.isEmpty) return const _Empty();
    final colors = widget.fixedColors ?? chartColors(context);
    // fixedColors are positional for the original list: keep them aligned after dropping empty slices.
    final cols = widget.fixedColors != null
        ? [for (var i = 0; i < widget.items.length; i++) if (widget.items[i].$2 > 0) colors[i]]
        : [for (var i = 0; i < items.length; i++) colors[i % colors.length]];
    final total = items.fold<double>(0, (s, e) => s + e.$2);
    final hot = _hot >= 0 && _hot < items.length ? items[_hot] : null;
    return LayoutBuilder(builder: (context, c) {
      final stacked = c.maxWidth < 380;
      final chart = SizedBox(
        width: 170,
        height: 170,
        child: Stack(alignment: Alignment.center, children: [
          PieChart(
            PieChartData(
              sectionsSpace: 3,
              centerSpaceRadius: 54,
              startDegreeOffset: -90,
              pieTouchData: PieTouchData(touchCallback: (e, r) {
                final i = r?.touchedSection?.touchedSectionIndex ?? -1;
                if (e is FlPointerExitEvent || !e.isInterestedForInteractions) {
                  if (_hot != -1) setState(() => _hot = -1);
                } else if (i != _hot) {
                  setState(() => _hot = i);
                }
              }),
              sections: [
                for (var i = 0; i < items.length; i++)
                  PieChartSectionData(
                    value: items[i].$2,
                    color: cols[i],
                    radius: i == _hot ? 26 : 20,
                    showTitle: false,
                  ),
              ],
            ),
            duration: kMed,
          ),
          Column(mainAxisSize: MainAxisSize.min, children: [
            Text(hot == null ? widget.center : (widget.unit == 'h' ? hoursText(hot.$2) : _fmt(hot.$2, widget.unit)), style: context.tt.titleLarge),
            Text(hot == null ? 'total' : hot.$1, style: context.tt.bodySmall, overflow: TextOverflow.ellipsis),
          ]),
        ]),
      );
      final legend = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < items.length; i++)
          MouseRegion(
            onEnter: (_) => setState(() => _hot = i),
            onExit: (_) => setState(() => _hot = -1),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Container(width: 9, height: 9, decoration: BoxDecoration(color: cols[i], borderRadius: BorderRadius.circular(3))),
                const SizedBox(width: 8),
                Expanded(child: Text(items[i].$1, overflow: TextOverflow.ellipsis, style: context.tt.bodyMedium?.copyWith(fontWeight: i == _hot ? FontWeight.w600 : FontWeight.w400))),
                const SizedBox(width: 8),
                Text('${(items[i].$2 / total * 100).round()}%', style: context.mono(size: 12, color: context.cs.onSurfaceVariant)),
              ]),
            ),
          ),
      ]);
      return stacked
          ? Column(children: [chart, const SizedBox(height: 12), legend])
          : Row(children: [chart, const SizedBox(width: 20), Expanded(child: legend)]);
    });
  }
}

String _fmt(double v, String unit) => '${v % 1 == 0 ? v.toInt() : v.toStringAsFixed(1)}$unit';

/// Ranked horizontal bars with the value at the end; hover or tap highlights a row.
class _HBars extends StatefulWidget {
  final List<(String, double)> items;
  final String unit;
  final int decimals;
  const _HBars({required this.items, required this.unit, this.decimals = 1});

  @override
  State<_HBars> createState() => _HBarsState();
}

class _HBarsState extends State<_HBars> {
  int _hot = -1;

  @override
  Widget build(BuildContext context) {
    final items = [...widget.items]..sort((a, b) => b.$2.compareTo(a.$2));
    if (items.isEmpty) return const _Empty(height: 120);
    final col = chartColors(context);
    final max = items.first.$2;
    return Column(children: [
      for (var i = 0; i < math.min(items.length, 8); i++)
        MouseRegion(
          onEnter: (_) => setState(() => _hot = i),
          onExit: (_) => setState(() => _hot = -1),
          child: GestureDetector(
            onTap: () => setState(() => _hot = _hot == i ? -1 : i),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(items[i].$1, overflow: TextOverflow.ellipsis, style: context.tt.bodyMedium)),
                  Text(widget.unit == 'h' ? hoursText(items[i].$2) : '${items[i].$2.toStringAsFixed(widget.decimals)}${widget.unit}', style: context.mono(size: 12, color: context.cs.onSurfaceVariant)),
                ]),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: max <= 0 ? 0 : items[i].$2 / max),
                    duration: kSlow,
                    curve: kEase,
                    builder: (_, v, _) => Stack(children: [
                      Container(height: 7, color: context.cs.surfaceContainerHighest),
                      FractionallySizedBox(
                        widthFactor: v.clamp(0.0, 1.0),
                        child: Container(height: 7, color: col[0].withValues(alpha: _hot == -1 || _hot == i ? 1 : 0.35)),
                      ),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
        ),
    ]);
  }
}

class _LabTable extends StatelessWidget {
  final List<Map<String, dynamic>> labs;
  const _LabTable({required this.labs});

  @override
  Widget build(BuildContext context) {
    if (labs.isEmpty) return const _Empty(height: 100);
    return Column(children: [
      for (final l in labs)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(l['lab'].toString(), style: context.tt.titleSmall)),
              AppBadge('${l['online']}/${l['devices']} online', tone: (l['online'] as num) > 0 ? BadgeTone.success : BadgeTone.neutral),
              if ((l['alerts'] as num) > 0) ...[const SizedBox(width: 6), AppBadge('${l['alerts']} alerts', tone: BadgeTone.danger)],
            ]),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Stack(children: [
                    Container(height: 6, color: context.cs.surfaceContainerHighest),
                    FractionallySizedBox(widthFactor: ((l['utilization'] as num).toDouble() / 100).clamp(0.0, 1.0), child: Container(height: 6, color: chartColors(context)[0])),
                  ]),
                ),
              ),
              const SizedBox(width: 10),
              Text('${l['utilization']}% · ${hoursText((l['hours'] as num).toDouble())}', style: context.tt.bodySmall),
            ]),
          ]),
        ),
    ]);
  }
}
