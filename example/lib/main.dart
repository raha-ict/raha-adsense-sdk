import 'package:flutter/material.dart';
import 'package:raha_adsense/raha_adsense.dart';

// Kept constant for the lifetime of this demo so refreshes use the same
// visitor identity when the backend compares the two placements.
const _visitorId = 'd151cfa8-6d7c-4ca4-8cf2-d298d0b33f36';
const _placementIds = <String>[
  '4d799cd3-3d47-4182-941a-4ecdcfe3c70d',
  'dba43ef5-b90a-48ba-af4f-27303cd6e699',
];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RahaAdsense.setup(
    appId: '308db30a-80a1-4b93-a4f0-be635b44c999',
    visitorId: _visitorId,
    deviceType: 'STB',
    os: 'android',
  );
  runApp(const AdsComparisonApp());
}

class AdsComparisonApp extends StatelessWidget {
  const AdsComparisonApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Raha ad placement check',
        theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo)),
        home: const AdsComparisonPage(),
      );
}

class AdsComparisonPage extends StatefulWidget {
  const AdsComparisonPage({super.key});

  @override
  State<AdsComparisonPage> createState() => _AdsComparisonPageState();
}

class _AdsComparisonPageState extends State<AdsComparisonPage> {
  int _refresh = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Ad placement comparison'),
          actions: [
            IconButton(
              tooltip: 'Refresh both ads',
              onPressed: () => setState(() => _refresh++),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Visitor ID: $_visitorId'),
                const SizedBox(height: 20),
                for (var i = 0; i < _placementIds.length; i++) ...[
                  Text('Placement ${i + 1}: ${_placementIds[i]}'),
                  const SizedBox(height: 8),
                  Container(
                    width: 728,
                    height: 90,
                    alignment: Alignment.center,
                    color: Colors.black12,
                    child: RahaBannerAd(
                      key: ValueKey('$_refresh-${_placementIds[i]}'),
                      size: RahaBannerSize.leaderboard728x90,
                      placementId: _placementIds[i],
                      fit: BoxFit.fill,
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
                FilledButton.icon(
                  onPressed: () => setState(() => _refresh++),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Refresh both ads'),
                ),
              ],
            ),
          ),
        ),
      );
}
