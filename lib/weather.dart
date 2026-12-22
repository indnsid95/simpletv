// Weather on the home screen: now, the next few hours and the next few days.
// Free, no account: Open-Meteo for the forecast, your internet address for
// the town (or the town you type in Settings → Weather location).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'config.dart';
import 'storage.dart';

class _Hour {
  final String label;
  final int code;
  final double temp;
  final bool day;
  const _Hour(this.label, this.code, this.temp, this.day);
}

class _Day {
  final String label;
  final int code;
  final double hi, lo;
  const _Day(this.label, this.code, this.hi, this.lo);
}

class _Forecast {
  final String place;
  final String unit; // F or C
  final double temp;
  final int code;
  final bool day;
  final List<_Hour> hours;
  final List<_Day> days;
  final DateTime at;
  const _Forecast(this.place, this.unit, this.temp, this.code, this.day, this.hours, this.days, this.at);
}

class Weather {
  static _Forecast? _cache;
  static String _cacheFor = '';

  static Future<_Forecast?> get({bool force = false}) async {
    final wanted = Storage.weatherCity;
    final c = _cache;
    if (!force && c != null && _cacheFor == wanted && DateTime.now().difference(c.at).inMinutes < 30) return c;
    try {
      double lat, lon;
      String place, country;
      if (wanted.isNotEmpty) {
        final r = await http
            .get(Uri.parse('https://geocoding-api.open-meteo.com/v1/search?count=1&name=${Uri.encodeQueryComponent(wanted)}'))
            .timeout(const Duration(seconds: 10));
        final res = (jsonDecode(r.body)['results'] as List?) ?? const [];
        if (res.isEmpty) return null;
        final g = res.first as Map;
        lat = (g['latitude'] as num).toDouble();
        lon = (g['longitude'] as num).toDouble();
        place = '${g['name']}';
        country = '${g['country_code'] ?? ''}';
      } else {
        final r = await http.get(Uri.parse('http://ip-api.com/json/?fields=status,city,lat,lon,countryCode')).timeout(const Duration(seconds: 10));
        final j = jsonDecode(r.body) as Map;
        if (j['status'] != 'success') return null;
        lat = (j['lat'] as num).toDouble();
        lon = (j['lon'] as num).toDouble();
        place = '${j['city']}';
        country = '${j['countryCode'] ?? ''}';
      }
      final f = const {'US', 'LR', 'MM', 'BS', 'KY', 'PW'}.contains(country.toUpperCase());
      final url = 'https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lon'
          '&current=temperature_2m,weather_code,is_day'
          '&hourly=temperature_2m,weather_code'
          '&daily=weather_code,temperature_2m_max,temperature_2m_min'
          '&timezone=auto&forecast_days=6${f ? '&temperature_unit=fahrenheit' : ''}';
      final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 12));
      final j = jsonDecode(r.body) as Map;
      final cur = j['current'] as Map;
      final nowTime = '${cur['time']}'; // 2026-12-22T16:30
      final hourly = j['hourly'] as Map;
      final ht = (hourly['time'] as List).cast<dynamic>();
      final hTemp = hourly['temperature_2m'] as List;
      final hCode = hourly['weather_code'] as List;
      final hours = <_Hour>[];
      for (var i = 0; i < ht.length && hours.length < 5; i++) {
        final t = '${ht[i]}';
        if (t.compareTo(nowTime) <= 0) continue;
        final h = int.tryParse(t.substring(11, 13)) ?? 0;
        final label = h == 0 ? '12a' : h < 12 ? '${h}a' : h == 12 ? '12p' : '${h - 12}p';
        hours.add(_Hour(label, (hCode[i] as num).toInt(), (hTemp[i] as num).toDouble(), h >= 7 && h < 18));
      }
      final daily = j['daily'] as Map;
      final dt = daily['time'] as List;
      final days = <_Day>[];
      const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      for (var i = 0; i < dt.length && days.length < 5; i++) {
        final d = DateTime.tryParse('${dt[i]}');
        final label = i == 0 ? 'Today' : (d == null ? '' : names[d.weekday - 1]);
        days.add(_Day(label, ((daily['weather_code'] as List)[i] as num).toInt(), ((daily['temperature_2m_max'] as List)[i] as num).toDouble(),
            ((daily['temperature_2m_min'] as List)[i] as num).toDouble()));
      }
      final fc = _Forecast(place, f ? 'F' : 'C', (cur['temperature_2m'] as num).toDouble(), (cur['weather_code'] as num).toInt(),
          cur['is_day'] == 1, hours, days, DateTime.now());
      _cache = fc;
      _cacheFor = wanted;
      return fc;
    } catch (_) {
      return _cache;
    }
  }

  static IconData icon(int code, {bool day = true}) {
    if (code == 0 || code == 1) return day ? Icons.wb_sunny : Icons.nights_stay;
    if (code == 2) return Icons.wb_cloudy;
    if (code == 3) return Icons.cloud;
    if (code == 45 || code == 48) return Icons.foggy;
    if (code >= 51 && code <= 67) return Icons.grain;
    if (code >= 71 && code <= 77) return Icons.ac_unit;
    if (code >= 80 && code <= 82) return Icons.grain;
    if (code == 85 || code == 86) return Icons.ac_unit;
    if (code >= 95) return Icons.thunderstorm;
    return Icons.wb_cloudy;
  }

  static String words(int code) {
    if (code == 0) return 'Clear';
    if (code == 1) return 'Mostly clear';
    if (code == 2) return 'Partly cloudy';
    if (code == 3) return 'Cloudy';
    if (code == 45 || code == 48) return 'Fog';
    if (code >= 51 && code <= 57) return 'Drizzle';
    if (code >= 61 && code <= 67) return 'Rain';
    if (code >= 71 && code <= 77) return 'Snow';
    if (code >= 80 && code <= 82) return 'Showers';
    if (code == 85 || code == 86) return 'Snow showers';
    if (code >= 95) return 'Thunderstorms';
    return '';
  }

  static Color tint(int code, bool day) {
    if ((code == 0 || code == 1) && day) return AppColors.gold;
    if (code >= 95) return const Color(0xFFFFD54F);
    if (code >= 71 && code <= 86 && code != 80 && code != 81 && code != 82) return Colors.white;
    return const Color(0xFFCFE0FA);
  }
}

/// The box on the right of the home screen.
class WeatherBox extends StatefulWidget {
  const WeatherBox({super.key});
  @override
  State<WeatherBox> createState() => _WeatherBoxState();
}

class _WeatherBoxState extends State<WeatherBox> {
  _Forecast? _f;
  bool _tried = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(minutes: 30), (_) => _load(force: true));
  }

  Future<void> _load({bool force = false}) async {
    final f = await Weather.get(force: force);
    if (mounted) {
      setState(() {
        _f = f;
        _tried = true;
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _t(double v) => '${v.round()}°';

  @override
  Widget build(BuildContext context) {
    final f = Weather._cache ?? _f; // picks up a new town from Settings straight away
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        color: const Color(0x66061C40),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: f == null
          ? Row(children: [
              const Icon(Icons.wb_cloudy, color: AppColors.muted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(_tried ? 'Weather not available' : 'Loading weather…', style: const TextStyle(color: AppColors.muted)),
              ),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(f.place, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.muted, fontSize: 13, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Row(children: [
                Icon(Weather.icon(f.code, day: f.day), color: Weather.tint(f.code, f.day), size: 40),
                const SizedBox(width: 10),
                Text('${_t(f.temp)}${f.unit}', style: const TextStyle(color: Colors.white, fontSize: 34, fontWeight: FontWeight.w700)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(Weather.words(f.code), maxLines: 2, style: const TextStyle(color: Colors.white, fontSize: 14)),
                ),
              ]),
              if (f.hours.isNotEmpty) ...[
                const SizedBox(height: 10),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  for (final h in f.hours)
                    Column(children: [
                      Text(h.label, style: const TextStyle(color: AppColors.muted, fontSize: 12)),
                      const SizedBox(height: 3),
                      Icon(Weather.icon(h.code, day: h.day), color: Weather.tint(h.code, h.day), size: 20),
                      const SizedBox(height: 3),
                      Text(_t(h.temp), style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                    ]),
                ]),
              ],
              if (f.days.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Divider(color: AppColors.border, height: 12),
                for (final d in f.days)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(children: [
                      SizedBox(width: 52, child: Text(d.label, style: const TextStyle(color: Colors.white, fontSize: 13))),
                      Icon(Weather.icon(d.code), color: Weather.tint(d.code, true), size: 18),
                      const Spacer(),
                      Text(_t(d.lo), style: const TextStyle(color: AppColors.muted, fontSize: 13)),
                      const SizedBox(width: 10),
                      Text(_t(d.hi), style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
                    ]),
                  ),
              ],
            ]),
    );
  }
}
