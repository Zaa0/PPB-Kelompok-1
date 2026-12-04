// Regression bug temuan uji di HP (5 Des):
// 1) tombol pengaturan di halaman awal tertutup isi halaman -> tidak bisa ditekan
// 2) dialog cari NIM: hasil pencarian hilang karena statusnya disimpan di
//    dalam builder dialog (dibuat ulang tiap setDlg) -> layar "diam saja"
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:project_pertama/data/api_client.dart';
import 'package:project_pertama/data/app_repository.dart';
import 'package:project_pertama/models/app_data.dart';
import 'package:project_pertama/main.dart';
import 'package:project_pertama/state/app_state.dart';

class ApiTiruan extends ApiClient {
  ApiTiruan()
      : super(
          baseUrl: 'http://127.0.0.1:9',
          // Panggilan lain dibalas JSON kosong supaya tes tidak menyentuh jaringan.
          client: MockClient((_) async => http.Response('{}', 200)),
        );

  @override
  Future<List<ApiRoom>> fetchRooms(String token) async => [];

  @override
  Future<List<ChatMessage>> fetchMessages(String token, String roomId,
          {int? after}) async =>
      [];

  @override
  Future<KunciRoom> fetchKunciRoom(String token, String roomId) async =>
      const KunciRoom(siap: false, punya: false);

  @override

  @override
  Future<AuthResult> me(String token) async => AuthResult(
        token: token,
        userId: 1,
        name: 'Andrian Yuza',
        realName: 'Andrian Yuza',
        nim: '2401020157',
        email: 'andrian@sampel.ac.id',
        isGuest: false,
      );

  @override
  Future<IdentitasServer> fetchIdentitas(String token) async =>
      const IdentitasServer(publicKey: null, encPriv: null, encSalt: null);

  @override
  Future<NimResult> findByNim(String token, String nim) async => NimResult(
        userId: 2,
        name: 'Fitri',
        realName: 'Fitri Arfiana',
        nim: nim,
      );
}

// Pompa beberapa frame: pumpAndSettle tidak bisa dipakai karena aplikasi
// menjalankan polling/pengatur waktu terus-menerus.
Future<void> _pompa(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

// Penyimpanan tiruan di memori.
class RepoSesi implements AppRepository {
  SessionData? sesi;

  @override
  Future<void> init() async {}

  @override
  Future<SessionData?> loadSession() async => sesi;

  @override
  Future<void> saveSession(SessionData s) async => sesi = s;

  @override
  Future<void> clearSession() async => sesi = null;

  @override
  Future<String?> loadSetting(String key) async => null;

  @override
  Future<void> saveSetting(String key, String value) async {}

  @override
  Future<void> clearAllData() async {}

  @override
  Future<String?> findAccountNameByEmail(String email) async => null;

  @override
  Future<void> saveAccount({required String name, required String email}) async {}

  @override
  Future<List<ChatRoom>?> loadRooms() async => null;

  @override
  Future<void> saveRooms(List<ChatRoom> rooms) async {}

  @override
  Future<List<ChatMessage>?> loadMessages(String roomId) async => null;

  @override
  Future<void> saveMessages(String roomId, List<ChatMessage> messages) async {}
}

void main() {
  testWidgets('tombol pengaturan di halaman awal bisa ditekan dan ada tombol kembali',
      (tester) async {
    // Layar HP: 400x900 logis (rasio piksel 1 supaya ukuran pas).
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 900);
    addTearDown(tester.view.reset);

    final app = AppState(api: ApiTiruan());
    await app.restore();
    await tester.pumpWidget(UniTalkApp(state: app));
    await _pompa(tester);

    // Sebelumnya sentuhan "nyangkut" di layer atas: transisi tidak pernah terjadi.
    await tester.tap(find.byTooltip('Pengaturan (alamat server)'));
    await _pompa(tester);

    expect(find.text('Alamat server'), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await _pompa(tester);
    expect(find.text('Mulai Berdiskusi Sekarang'), findsOneWidget);
  });

  testWidgets('cari NIM: hasil muncul di dialog, bukan diam saja', (tester) async {
    // Layar lebar: tombol "Chat pribadi" ada di header, bukan di FAB.
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);

    // Sesi tersimpan seperti hasil login sebelumnya (punya token).
    final repo = RepoSesi();
    await repo.saveSession(SessionData(
      isGuest: false,
      displayName: 'Andrian Yuza',
      realName: 'Andrian Yuza',
      nim: '2401020157',
      token: 'token-uji',
      userId: '1',
    ));
    final app = AppState(repository: repo, api: ApiTiruan());
    await app.restore();
    await tester.pumpWidget(UniTalkApp(state: app));
    await _pompa(tester);

    await tester.tap(find.byTooltip('Chat pribadi (cari NIM)'));
    await _pompa(tester);

    await tester.enterText(find.widgetWithText(TextField, 'NIM mahasiswa'), '2401020135');
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.byIcon(Icons.search)),
    );
    await _pompa(tester);

    expect(find.text('Fitri Arfiana'), findsOneWidget);
    expect(find.text('NIM 2401020135'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Chat'), findsOneWidget);

    // Tutup dialog & hentikan polling supaya tidak ada pengatur waktu tersisa.
    await tester.tap(find.text('Tutup'));
    await _pompa(tester);
    app.dispose();
    await tester.pumpWidget(const SizedBox());
  });
}
