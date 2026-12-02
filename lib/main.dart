import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  tzdata.initializeTimeZones();
  runApp(const JadwalShalatApp());
}

class JadwalShalatApp extends StatelessWidget {
  const JadwalShalatApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Jadwal Shalat',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: Colors.white,
        fontFamily: 'Roboto',
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF82BED3)),
      ),
      home: const PrayerHomePage(),
    );
  }
}

class CityResult {
  final String name;
  final String country;
  final double latitude;
  final double longitude;
  final String timezone;

  const CityResult({
    required this.name,
    required this.country,
    required this.latitude,
    required this.longitude,
    required this.timezone,
  });

  factory CityResult.fromJson(Map<String, dynamic> json) => CityResult(
        name: json['name'] ?? 'Unknown',
        country: json['country'] ?? '',
        latitude: (json['latitude'] as num).toDouble(),
        longitude: (json['longitude'] as num).toDouble(),
        timezone: json['timezone'] ?? 'UTC',
      );

  String get label => country.isEmpty ? name : '$name, $country';
}

class PrayerHomePage extends StatefulWidget {
  const PrayerHomePage({super.key});

  @override
  State<PrayerHomePage> createState() => _PrayerHomePageState();
}

class _PrayerHomePageState extends State<PrayerHomePage> {
  static const Color skyBlue = Color(0xFF82BED3);
  static const Color cardColor = Color(0xFFF7F7F7);

  Timer? _clockTimer;
  DateTime _now = DateTime.now();

  bool _loading = true;
  bool _usingGps = true;
  String? _error;
  String _placeName = 'Mencari lokasi...';
  double? _latitude;
  double? _longitude;
  String _timezoneName = 'Asia/Jakarta';
  late tz.Location _timezone;

  Map<String, String> _prayerTimes = {};
  String _temperature = '--';
  String _weatherDescription = 'Memuat cuaca...';
  int? _weatherCode;
  bool _isDay = true;

  static const List<MapEntry<String, String>> prayerLabels = [
    MapEntry('Subuh', 'Fajr'),
    MapEntry('Dzuhur', 'Dhuhr'),
    MapEntry('Ashar', 'Asr'),
    MapEntry('Maghrib', 'Maghrib'),
    MapEntry('Isya', 'Isha'),
  ];

  @override
  void initState() {
    super.initState();
    _timezone = tz.getLocation(_timezoneName);
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    _loadGpsLocation();
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  tz.TZDateTime get _activeNow {
    try {
      return tz.TZDateTime.from(DateTime.now(), _timezone);
    } catch (_) {
      return tz.TZDateTime.from(DateTime.now(), tz.local);
    }
  }

  Future<void> _loadGpsLocation() async {
    setState(() {
      _loading = true;
      _error = null;
      _usingGps = true;
    });

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        throw Exception('Layanan lokasi belum aktif. Aktifkan GPS lalu coba lagi.');
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied) {
        throw Exception('Izin lokasi ditolak. Izinkan akses lokasi untuk menggunakan fitur ini.');
      }
      if (permission == LocationPermission.deniedForever) {
        throw Exception('Izin lokasi ditolak permanen. Aktifkan izin lokasi melalui pengaturan aplikasi.');
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 20),
        ),
      );

      String place = 'Lokasi saya';
      try {
        final placemarks = await placemarkFromCoordinates(
          position.latitude,
          position.longitude,
        );
        if (placemarks.isNotEmpty) {
          final p = placemarks.first;
          place = [p.locality, p.subAdministrativeArea, p.country]
              .where((e) => e != null && e.trim().isNotEmpty)
              .take(2)
              .join(', ');
          if (place.isEmpty) place = 'Lokasi saya';
        }
      } catch (_) {}

      await _loadForCoordinates(
        latitude: position.latitude,
        longitude: position.longitude,
        placeName: place,
        timezoneName: DateTime.now().timeZoneName == 'WIB'
            ? 'Asia/Jakarta'
            : 'Asia/Jakarta',
        usingGps: true,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _loadForCoordinates({
    required double latitude,
    required double longitude,
    required String placeName,
    required String timezoneName,
    required bool usingGps,
  }) async {
    setState(() {
      _loading = true;
      _error = null;
      _usingGps = usingGps;
    });

    try {
      final zone = _safeTimezone(timezoneName);
      final localNow = tz.TZDateTime.from(DateTime.now(), zone);
      final date = DateFormat('dd-MM-yyyy').format(localNow);

      final prayerUri = Uri.https('api.aladhan.com', '/v1/timings/$date', {
        'latitude': latitude.toString(),
        'longitude': longitude.toString(),
        'method': '20',
      });
      final weatherUri = Uri.https('api.open-meteo.com', '/v1/forecast', {
        'latitude': latitude.toString(),
        'longitude': longitude.toString(),
        'current': 'temperature_2m,weather_code,is_day',
        'timezone': timezoneName,
      });

      final responses = await Future.wait([
        http.get(prayerUri).timeout(const Duration(seconds: 20)),
        http.get(weatherUri).timeout(const Duration(seconds: 20)),
      ]);

      if (responses[0].statusCode != 200) {
        throw Exception('Gagal mengambil jadwal shalat. Periksa koneksi internet.');
      }
      final prayerJson = jsonDecode(responses[0].body);
      if (prayerJson['code'] != 200) {
        throw Exception('Data jadwal shalat tidak tersedia untuk lokasi ini.');
      }
      final timings = prayerJson['data']['timings'] as Map<String, dynamic>;

      String cleanTime(dynamic value) =>
          value.toString().split(' ').first.substring(0, 5);

      final newTimes = <String, String>{
        for (final entry in prayerLabels)
          entry.key: cleanTime(timings[entry.value]),
      };

      String temp = '--';
      String description = 'Cuaca tidak tersedia';
      int? code;
      bool isDay = true;
      if (responses[1].statusCode == 200) {
        final weatherJson = jsonDecode(responses[1].body);
        final current = weatherJson['current'];
        temp = (current['temperature_2m'] as num).round().toString();
        code = (current['weather_code'] as num).toInt();
        isDay = (current['is_day'] as num).toInt() == 1;
        description = _weatherText(code!);
      }

      if (!mounted) return;
      setState(() {
        _latitude = latitude;
        _longitude = longitude;
        _placeName = placeName;
        _timezoneName = timezoneName;
        _timezone = zone;
        _prayerTimes = newTimes;
        _temperature = temp;
        _weatherDescription = description;
        _weatherCode = code;
        _isDay = isDay;
        _loading = false;
        _usingGps = usingGps;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  tz.Location _safeTimezone(String name) {
    try {
      return tz.getLocation(name);
    } catch (_) {
      return tz.getLocation('Asia/Jakarta');
    }
  }

  String _weatherText(int code) {
    if (code == 0) return 'Cerah';
    if ([1, 2].contains(code)) return 'Cerah Berawan';
    if (code == 3) return 'Berawan';
    if ([45, 48].contains(code)) return 'Berkabut';
    if ([51, 53, 55, 56, 57].contains(code)) return 'Gerimis';
    if ([61, 63, 65, 66, 67, 80, 81, 82].contains(code)) return 'Hujan';
    if ([71, 73, 75, 77, 85, 86].contains(code)) return 'Salju';
    if ([95, 96, 99].contains(code)) return 'Badai petir';
    return 'Kondisi cuaca';
  }

  IconData get _weatherIcon {
    final code = _weatherCode;
    if (code == null) return Icons.cloud_outlined;
    if (code == 0) return _isDay ? Icons.wb_sunny_rounded : Icons.nightlight_round;
    if ([1, 2].contains(code)) return Icons.cloud_queue_rounded;
    if ([3, 45, 48].contains(code)) return Icons.cloud_rounded;
    if ([51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82].contains(code)) {
      return Icons.cloudy_snowing;
    }
    if ([95, 96, 99].contains(code)) return Icons.thunderstorm_rounded;
    return Icons.ac_unit_rounded;
  }

  Future<List<CityResult>> _searchCities(String query) async {
    final uri = Uri.https('geocoding-api.open-meteo.com', '/v1/search', {
      'name': query,
      'count': '20',
      'language': 'id',
      'format': 'json',
    });
    final response = await http.get(uri).timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) throw Exception('Pencarian kota gagal.');
    final json = jsonDecode(response.body);
    final results = (json['results'] as List? ?? []);
    return results.map((e) => CityResult.fromJson(e)).toList();
  }

  Future<void> _showCityPicker() async {
    final controller = TextEditingController();
    List<CityResult> results = [];
    bool searching = false;
    String? message;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          Future<void> search() async {
            final query = controller.text.trim();
            if (query.length < 2) {
              setSheetState(() => message = 'Masukkan minimal 2 karakter.');
              return;
            }
            setSheetState(() {
              searching = true;
              message = null;
              results = [];
            });
            try {
              final found = await _searchCities(query);
              setSheetState(() {
                results = found;
                searching = false;
                if (found.isEmpty) message = 'Kota tidak ditemukan.';
              });
            } catch (e) {
              setSheetState(() {
                searching = false;
                message = 'Tidak dapat mencari kota. Periksa internet.';
              });
            }
          }

          return Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 22,
              bottom: MediaQuery.of(context).viewInsets.bottom + 20,
            ),
            child: SizedBox(
              height: MediaQuery.of(context).size.height * 0.68,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Pilih Kota',
                      style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: controller,
                          textInputAction: TextInputAction.search,
                          onSubmitted: (_) => search(),
                          decoration: InputDecoration(
                            hintText: 'Cari kota di seluruh dunia',
                            prefixIcon: const Icon(Icons.search),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        onPressed: search,
                        icon: const Icon(Icons.arrow_forward),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (searching) const LinearProgressIndicator(),
                  if (message != null)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(message!, style: const TextStyle(color: Colors.black54)),
                    ),
                  Expanded(
                    child: ListView.separated(
                      itemCount: results.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, index) {
                        final city = results[index];
                        return ListTile(
                          leading: const Icon(Icons.location_city),
                          title: Text(city.name),
                          subtitle: Text(city.country),
                          onTap: () {
                            Navigator.pop(sheetContext);
                            _loadForCoordinates(
                              latitude: city.latitude,
                              longitude: city.longitude,
                              placeName: city.label,
                              timezoneName: city.timezone,
                              usingGps: false,
                            );
                          },
                        );
                      },
                    ),
                  ),
                  const Text(
                    'Pencarian menggunakan database kota internasional.',
                    style: TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    controller.dispose();
  }

  DateTime? _parsePrayerTime(String value, tz.TZDateTime base) {
    final parts = value.split(':');
    if (parts.length != 2) return null;
    return tz.TZDateTime(
      _timezone,
      base.year,
      base.month,
      base.day,
      int.tryParse(parts[0]) ?? 0,
      int.tryParse(parts[1]) ?? 0,
    );
  }

  ({String name, String time, Duration remaining})? get _nextPrayer {
    if (_prayerTimes.isEmpty) return null;
    final now = _activeNow;
    for (final entry in prayerLabels) {
      final value = _prayerTimes[entry.key];
      if (value == null) continue;
      final target = _parsePrayerTime(value, now);
      if (target != null && target.isAfter(now)) {
        return (name: entry.key, time: value, remaining: target.difference(now));
      }
    }
    final fajr = _prayerTimes['Subuh'];
    if (fajr != null) {
      final parts = fajr.split(':');
      final tomorrow = tz.TZDateTime(
        _timezone,
        now.year,
        now.month,
        now.day + 1,
        int.parse(parts[0]),
        int.parse(parts[1]),
      );
      return (name: 'Subuh', time: fajr, remaining: tomorrow.difference(now));
    }
    return null;
  }

  String _durationText(Duration duration) {
    final hours = duration.inHours.toString().padLeft(2, '0');
    final minutes = (duration.inMinutes % 60).toString().padLeft(2, '0');
    final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
    return '$hours:$minutes:$seconds';
  }

  String _formatClock(DateTime date) {
    try {
      return DateFormat('HH:mm').format(tz.TZDateTime.from(date, _timezone));
    } catch (_) {
      return DateFormat('HH:mm').format(date);
    }
  }

  Future<void> _refresh() async {
    if (_usingGps || _latitude == null || _longitude == null) {
      await _loadGpsLocation();
    } else {
      await _loadForCoordinates(
        latitude: _latitude!,
        longitude: _longitude!,
        placeName: _placeName,
        timezoneName: _timezoneName,
        usingGps: false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final next = _nextPrayer;
    final clock = _activeNow;
    return Scaffold(
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: _refresh,
          color: Colors.black,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(child: _weatherHeader(clock)),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 28, 24, 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          InkWell(
                            onTap: _loadGpsLocation,
                            borderRadius: BorderRadius.circular(30),
                            child: Container(
                              width: 50,
                              height: 50,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.black, width: 2.5),
                              ),
                              child: Icon(
                                Icons.location_on_outlined,
                                size: 30,
                                color: _usingGps ? Colors.black : Colors.black54,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _placeName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12, color: Colors.black54),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            onPressed: _showCityPicker,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.black,
                              side: const BorderSide(color: Colors.black, width: 2.5),
                              shape: const StadiumBorder(),
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('Pilih Kota', style: TextStyle(fontWeight: FontWeight.bold)),
                                SizedBox(width: 12),
                                Icon(Icons.arrow_drop_down, size: 22),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      const Center(
                        child: Text(
                          'Jadwal Shalat',
                          style: TextStyle(fontSize: 34, fontWeight: FontWeight.w800),
                        ),
                      ),
                      const SizedBox(height: 30),
                      if (_error != null) _errorPanel(),
                      if (_loading && _prayerTimes.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 30),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      if (!_loading && _error == null && next != null) ...[
                        const Text(
                          'Waktu shalat terdekat',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 10),
                        _nextPrayerCard(next),
                        const SizedBox(height: 26),
                        const Text(
                          'Waktu shalat lainnya',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 10),
                        ...prayerLabels.map((entry) => Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: _prayerCard(entry.key, _prayerTimes[entry.key] ?? '--:--'),
                            )),
                        const SizedBox(height: 12),
                        Center(
                          child: Text(
                            'Waktu mengikuti zona waktu $_timezoneName'.replaceFirst('\$ ', ''),
                            style: const TextStyle(fontSize: 12, color: Colors.black54),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _weatherHeader(tz.TZDateTime clock) {
    return Container(
      width: double.infinity,
      height: 374,
      color: skyBlue,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const SizedBox(height: 30),
          Text(
            DateFormat('HH.mm').format(clock),
            style: const TextStyle(fontSize: 34, color: Colors.white, fontWeight: FontWeight.w300),
          ),
          const SizedBox(height: 22),
          Icon(_weatherIcon, size: 96, color: Colors.white),
          const SizedBox(height: 2),
          Text(
            _temperature == '--' ? '--°C' : '$_temperature°C',
            style: const TextStyle(fontSize: 30, color: Colors.white, fontWeight: FontWeight.w300),
          ),
          Text(
            _weatherDescription,
            style: const TextStyle(fontSize: 28, color: Colors.white, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _errorPanel() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 22),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF4F2),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.red.shade200),
      ),
      child: Column(
        children: [
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _usingGps ? _loadGpsLocation : _refresh,
            icon: const Icon(Icons.refresh),
            label: const Text('Coba Lagi'),
          ),
        ],
      ),
    );
  }

  Widget _nextPrayerCard(({String name, String time, Duration remaining}) next) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 25),
      decoration: BoxDecoration(
        color: cardColor,
        border: Border.all(color: Colors.black, width: 3),
        borderRadius: BorderRadius.circular(28),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(next.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                Text(
                  'Dalam waktu ${_durationText(next.remaining)}',
                  style: const TextStyle(fontSize: 14),
                ),
              ],
            ),
          ),
          Text(next.time, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  Widget _prayerCard(String name, String time) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 29),
      decoration: BoxDecoration(
        color: cardColor,
        border: Border.all(color: Colors.black, width: 3),
        borderRadius: BorderRadius.circular(28),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          ),
          Text(time, style: const TextStyle(fontSize: 23, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}