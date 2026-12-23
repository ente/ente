import "dart:ui";

class ChangeLogStrings {
  const ChangeLogStrings({
    required this.tapToContinue,
    required this.takeALook,
    required this.giftStorage,
    required this.signUp,
    required this.more,
    required this.summary,
    required this.albumName,
    required this.memoryVideos,
    required this.placeMap,
    required this.details,
    required this.postQuantum,
    required this.battery,
  });

  final String tapToContinue;
  final String takeALook;
  final String giftStorage;
  final String signUp;
  final String more;
  final String summary;
  final String albumName;
  final (String, String) memoryVideos;
  final (String, String) placeMap;
  final (String, String) details;
  final (String, String) postQuantum;
  final (String, String) battery;

  static ChangeLogStrings of(Locale locale) {
    final country = locale.countryCode;
    final key = country != null && country.isNotEmpty
        ? "${locale.languageCode}_$country"
        : locale.languageCode;
    return _translations[key] ??
        _translations[locale.languageCode] ??
        _translations["en"]!;
  }
}

const _translations = {
  "en": ChangeLogStrings(
    giftStorage: "Gift free storage",
    signUp: "Sign up for Ente",
    tapToContinue: "Tap to continue",
    takeALook: "Take a look",
    more: "Also in this update",
    summary: "Share memories as videos, get post-quantum encryption, and more.",
    albumName: "Our year",
    memoryVideos: (
      "Memories as videos",
      "Turn a memory into a video to share.",
    ),
    placeMap: (
      "See a place on the map",
      "Open a place and tap the map button.",
    ),
    details: (
      "Swipe through photo details",
      "No need to close one to see the next.",
    ),
    postQuantum: (
      "Post-quantum encryption",
      "Sharing, sign-in and casting are now ready for quantum computers.",
    ),
    battery: ("Easier on your battery", "Ente uses less power when left open."),
  ),
  "ca": ChangeLogStrings(
    giftStorage: "Regala emmagatzematge gratuït",
    signUp: "Registra't a Ente",
    tapToContinue: "Toca per continuar",
    takeALook: "Fes-hi un cop d'ull",
    more: "També en aquesta actualització",
    summary: "Records com a vídeos, xifratge postquàntic i molt més.",
    albumName: "El nostre any",
    memoryVideos: (
      "Comparteix records com a vídeos",
      "Converteix un record en un vídeo que pots enviar a qualsevol persona.",
    ),
    placeMap: ("Mira un lloc al mapa", "Obre un lloc i toca el botó del mapa."),
    details: (
      "Llisca entre detalls de fotos",
      "Mira els detalls de la foto següent amb un sol gest.",
    ),
    postQuantum: (
      "Xifratge postquàntic",
      "La compartició, l'inici de sessió i la transmissió ja estan preparats per als ordinadors quàntics.",
    ),
    battery: (
      "Gasta menys bateria",
      "Ente consumeix menys quan no toques la pantalla.",
    ),
  ),
  "cs": ChangeLogStrings(
    giftStorage: "Darujte úložiště zdarma",
    signUp: "Zaregistrujte se do Ente",
    tapToContinue: "Klepnutím pokračujte",
    takeALook: "Podívejte se",
    more: "Také v této aktualizaci",
    summary: "Vzpomínky jako videa, postkvantové šifrování a mnoho dalšího.",
    albumName: "Náš rok",
    memoryVideos: (
      "Sdílejte vzpomínky jako videa",
      "Proměňte vzpomínku ve video, které můžete komukoli poslat.",
    ),
    placeMap: (
      "Zobrazte si místo na mapě",
      "Otevřete místo a klepněte na tlačítko mapy.",
    ),
    details: (
      "Přejíždějte mezi detaily fotek",
      "Detaily další fotky zobrazíte jedním přejetím.",
    ),
    postQuantum: (
      "Postkvantové šifrování",
      "Sdílení, přihlašování a přenášení jsou nyní připravené na kvantové počítače.",
    ),
    battery: (
      "Šetří baterii",
      "Ente spotřebuje méně energie, když se nedotýkáte obrazovky.",
    ),
  ),
  "de": ChangeLogStrings(
    giftStorage: "Gratis-Speicher verschenken",
    signUp: "Bei Ente registrieren",
    tapToContinue: "Zum Fortfahren antippen",
    takeALook: "Ansehen",
    more: "Außerdem in diesem Update",
    summary: "Erinnerungen als Videos, Post-Quanten-Verschlüsselung und mehr.",
    albumName: "Unser Jahr",
    memoryVideos: (
      "Teile Erinnerungen als Videos",
      "Mach aus einer Erinnerung ein Video, das du allen schicken kannst.",
    ),
    placeMap: (
      "Orte auf der Karte ansehen",
      "Öffne einen Ort und tippe auf das Kartensymbol.",
    ),
    details: (
      "Durch Fotodetails wischen",
      "Sieh dir die Details des nächsten Fotos mit einem Wisch an.",
    ),
    postQuantum: (
      "Post-Quanten-Verschlüsselung",
      "Teilen, Anmelden und Übertragen sind jetzt bereit für Quantencomputer.",
    ),
    battery: (
      "Schont deinen Akku",
      "Ente braucht weniger Strom, wenn du nichts antippst.",
    ),
  ),
  "es": ChangeLogStrings(
    giftStorage: "Regala almacenamiento gratis",
    signUp: "Regístrate en Ente",
    tapToContinue: "Toca para continuar",
    takeALook: "Echa un vistazo",
    more: "También en esta actualización",
    summary: "Recuerdos como vídeos, cifrado poscuántico y mucho más.",
    albumName: "Nuestro año",
    memoryVideos: (
      "Comparte recuerdos como vídeos",
      "Convierte un recuerdo en un vídeo que puedes enviar a cualquiera.",
    ),
    placeMap: (
      "Mira un lugar en el mapa",
      "Abre un lugar y toca el botón del mapa.",
    ),
    details: (
      "Desliza entre detalles de fotos",
      "Mira los detalles de la siguiente foto con un solo gesto.",
    ),
    postQuantum: (
      "Cifrado poscuántico",
      "El uso compartido, el inicio de sesión y la transmisión ya están listos para la computación cuántica.",
    ),
    battery: (
      "Gasta menos batería",
      "Ente consume menos cuando no tocas la pantalla.",
    ),
  ),
  "fr": ChangeLogStrings(
    giftStorage: "Offrez du stockage gratuit",
    signUp: "Inscrivez-vous à Ente",
    tapToContinue: "Appuyez pour continuer",
    takeALook: "Jetez un œil",
    more: "Aussi dans cette mise à jour",
    summary: "Souvenirs en vidéo, chiffrement post-quantique, et plus encore.",
    albumName: "Notre année",
    memoryVideos: (
      "Partagez vos souvenirs en vidéo",
      "Transformez un souvenir en vidéo à envoyer à qui vous voulez.",
    ),
    placeMap: (
      "Voyez un lieu sur la carte",
      "Ouvrez un lieu et touchez le bouton de la carte.",
    ),
    details: (
      "Balayez les détails des photos",
      "Voyez les détails de la photo suivante d’un seul geste.",
    ),
    postQuantum: (
      "Chiffrement post-quantique",
      "Le partage, la connexion et la diffusion sont désormais prêts pour les ordinateurs quantiques.",
    ),
    battery: (
      "Ménage votre batterie",
      "Ente consomme moins quand vous ne touchez pas l’écran.",
    ),
  ),
  "id": ChangeLogStrings(
    giftStorage: "Hadiahkan penyimpanan gratis",
    signUp: "Daftar ke Ente",
    tapToContinue: "Ketuk untuk melanjutkan",
    takeALook: "Coba lihat",
    more: "Juga di pembaruan ini",
    summary: "Kenangan sebagai video, enkripsi pascakuantum, dan lainnya.",
    albumName: "Tahun kita",
    memoryVideos: (
      "Bagikan kenangan sebagai video",
      "Ubah kenangan menjadi video yang bisa kamu kirim ke siapa saja.",
    ),
    placeMap: ("Lihat tempat di peta", "Buka tempat, lalu ketuk tombol peta."),
    details: (
      "Geser antar rincian foto",
      "Lihat rincian foto berikutnya dengan sekali geser.",
    ),
    postQuantum: (
      "Enkripsi pascakuantum",
      "Fitur berbagi, masuk, dan transmisi kini siap untuk era komputer kuantum.",
    ),
    battery: (
      "Lebih hemat baterai",
      "Ente memakai lebih sedikit daya saat layar tidak disentuh.",
    ),
  ),
  "it": ChangeLogStrings(
    giftStorage: "Regala spazio gratuito",
    signUp: "Iscriviti a Ente",
    tapToContinue: "Tocca per continuare",
    takeALook: "Dai un’occhiata",
    more: "Anche in questo aggiornamento",
    summary:
        "Ricordi come video, crittografia post-quantistica e altro ancora.",
    albumName: "Il nostro anno",
    memoryVideos: (
      "Condividi i ricordi come video",
      "Trasforma un ricordo in un video da inviare a chi vuoi.",
    ),
    placeMap: (
      "Guarda un luogo sulla mappa",
      "Apri un luogo e tocca il pulsante della mappa.",
    ),
    details: (
      "Scorri i dettagli delle foto",
      "Guarda i dettagli della foto successiva con un gesto.",
    ),
    postQuantum: (
      "Crittografia post-quantistica",
      "Condivisione, accesso e trasmissione sono ora pronti per i computer quantistici.",
    ),
    battery: (
      "Consuma meno batteria",
      "Ente usa meno energia quando non tocchi lo schermo.",
    ),
  ),
  "ja": ChangeLogStrings(
    giftStorage: "無料ストレージを贈る",
    signUp: "Enteに登録",
    tapToContinue: "タップして続行",
    takeALook: "見てみる",
    more: "今回のアップデートではほかにも",
    summary: "思い出の動画化、耐量子暗号など、新機能をご紹介します。",
    albumName: "私たちの一年",
    memoryVideos: ("思い出を動画で共有", "思い出を動画にして、誰にでも送れます。"),
    placeMap: ("場所を地図で見る", "場所を開いて、地図ボタンをタップします。"),
    details: ("写真の詳細をスワイプ", "スワイプするだけで次の写真の詳細を見られます。"),
    postQuantum: ("耐量子暗号", "共有、ログイン、キャストが量子コンピューターの時代に対応しました。"),
    battery: ("バッテリーにやさしく", "画面に触れていない間、Ente の電力消費を抑えます。"),
  ),
  "ko": ChangeLogStrings(
    giftStorage: "무료 저장 공간 선물하기",
    signUp: "Ente 가입하기",
    tapToContinue: "계속하려면 누르세요",
    takeALook: "살펴보기",
    more: "이번 업데이트의 다른 소식",
    summary: "추억 동영상, 양자 내성 암호화 등 새로운 기능을 만나 보세요.",
    albumName: "우리의 한 해",
    memoryVideos: ("추억을 동영상으로 공유", "추억을 누구에게나 보낼 수 있는 동영상으로 만들어 보세요."),
    placeMap: ("장소를 지도에서 보기", "장소를 열고 지도 버튼을 탭하세요."),
    details: ("사진 세부 정보 넘겨 보기", "한 번 밀면 다음 사진의 세부 정보가 보여요."),
    postQuantum: ("양자 내성 암호화", "이제 공유, 로그인, 캐스트가 양자 컴퓨터 시대에 대비되어 있어요."),
    battery: ("배터리를 더 적게 사용", "화면을 만지지 않을 때 Ente가 전력을 덜 써요."),
  ),
  "nl": ChangeLogStrings(
    giftStorage: "Geef gratis opslag cadeau",
    signUp: "Registreer bij Ente",
    tapToContinue: "Tik om door te gaan",
    takeALook: "Neem een kijkje",
    more: "Ook in deze update",
    summary: "Herinneringen als video's, post-quantumencryptie en meer.",
    albumName: "Ons jaar",
    memoryVideos: (
      "Deel herinneringen als video's",
      "Maak van een herinnering een video die je naar iedereen kunt sturen.",
    ),
    placeMap: (
      "Bekijk een plek op de kaart",
      "Open een plek en tik op de kaartknop.",
    ),
    details: (
      "Veeg door fotodetails",
      "Bekijk de details van de volgende foto met één veeg.",
    ),
    postQuantum: (
      "Post-quantumencryptie",
      "Delen, inloggen en casten zijn nu klaar voor quantumcomputers.",
    ),
    battery: (
      "Zuiniger met je batterij",
      "Ente verbruikt minder als je het scherm niet aanraakt.",
    ),
  ),
  "no": ChangeLogStrings(
    giftStorage: "Gi bort gratis lagring",
    signUp: "Registrer deg hos Ente",
    tapToContinue: "Trykk for å fortsette",
    takeALook: "Ta en titt",
    more: "Også i denne oppdateringen",
    summary: "Minner som videoer, postkvantekryptering og mer.",
    albumName: "Året vårt",
    memoryVideos: (
      "Del minner som videoer",
      "Gjør et minne om til en video du kan sende til hvem som helst.",
    ),
    placeMap: ("Se et sted på kartet", "Åpne et sted og trykk på kartknappen."),
    details: (
      "Sveip gjennom bildedetaljer",
      "Se detaljene for neste bilde med ett sveip.",
    ),
    postQuantum: (
      "Postkvantekryptering",
      "Deling, innlogging og casting er nå klare for kvantedatamaskiner.",
    ),
    battery: (
      "Sparer batteri",
      "Ente bruker mindre strøm når du ikke berører skjermen.",
    ),
  ),
  "pl": ChangeLogStrings(
    giftStorage: "Podaruj darmową przestrzeń",
    signUp: "Zarejestruj się w Ente",
    tapToContinue: "Naciśnij, aby kontynuować",
    takeALook: "Rzuć okiem",
    more: "Także w tej aktualizacji",
    summary: "Wspomnienia jako filmy, szyfrowanie postkwantowe i nie tylko.",
    albumName: "Nasz rok",
    memoryVideos: (
      "Udostępniaj wspomnienia jako filmy",
      "Zamień wspomnienie w film, który wyślesz każdemu.",
    ),
    placeMap: (
      "Zobacz miejsce na mapie",
      "Otwórz miejsce i stuknij przycisk mapy.",
    ),
    details: (
      "Przesuwaj szczegóły zdjęć",
      "Zobacz szczegóły kolejnego zdjęcia jednym przesunięciem.",
    ),
    postQuantum: (
      "Szyfrowanie postkwantowe",
      "Udostępnianie, logowanie i przesyłanie na TV są już gotowe na erę komputerów kwantowych.",
    ),
    battery: (
      "Oszczędza baterię",
      "Ente zużywa mniej energii, gdy nie dotykasz ekranu.",
    ),
  ),
  "pt_BR": ChangeLogStrings(
    giftStorage: "Dê armazenamento grátis",
    signUp: "Cadastre-se no Ente",
    tapToContinue: "Toque para continuar",
    takeALook: "Dê uma olhada",
    more: "Também nesta atualização",
    summary: "Memórias como vídeos, criptografia pós-quântica e muito mais.",
    albumName: "Nosso ano",
    memoryVideos: (
      "Compartilhe memórias como vídeos",
      "Transforme uma memória em um vídeo para enviar a quem quiser.",
    ),
    placeMap: (
      "Veja um lugar no mapa",
      "Abra um lugar e toque no botão do mapa.",
    ),
    details: (
      "Deslize pelos detalhes",
      "Veja os detalhes da próxima foto com um só gesto.",
    ),
    postQuantum: (
      "Criptografia pós-quântica",
      "O compartilhamento, o login e a transmissão agora estão prontos para os computadores quânticos.",
    ),
    battery: (
      "Gasta menos bateria",
      "O Ente usa menos energia quando você não toca na tela.",
    ),
  ),
  "pt_PT": ChangeLogStrings(
    giftStorage: "Ofereça armazenamento grátis",
    signUp: "Registe-se no Ente",
    tapToContinue: "Toque para continuar",
    takeALook: "Dê uma vista de olhos",
    more: "Também nesta atualização",
    summary: "Memórias como vídeos, encriptação pós-quântica e muito mais.",
    albumName: "O nosso ano",
    memoryVideos: (
      "Partilhe memórias como vídeos",
      "Transforme uma memória num vídeo para enviar a quem quiser.",
    ),
    placeMap: (
      "Veja um local no mapa",
      "Abra um local e toque no botão do mapa.",
    ),
    details: (
      "Deslize pelos detalhes",
      "Veja os detalhes da foto seguinte com um só gesto.",
    ),
    postQuantum: (
      "Encriptação pós-quântica",
      "A partilha, o início de sessão e a transmissão estão agora prontos para os computadores quânticos.",
    ),
    battery: (
      "Gasta menos bateria",
      "O Ente usa menos energia quando não toca no ecrã.",
    ),
  ),
  "ro": ChangeLogStrings(
    giftStorage: "Oferiți spațiu gratuit",
    signUp: "Înregistrați-vă la Ente",
    tapToContinue: "Atingeți pentru a continua",
    takeALook: "Aruncați o privire",
    more: "Tot în această actualizare",
    summary:
        "Amintiri ca videoclipuri, criptare post-cuantică și multe altele.",
    albumName: "Anul nostru",
    memoryVideos: (
      "Distribuiți amintiri ca videoclipuri",
      "Transformați o amintire într-un videoclip pe care îl puteți trimite oricui.",
    ),
    placeMap: (
      "Vedeți un loc pe hartă",
      "Deschideți un loc și atingeți butonul hărții.",
    ),
    details: (
      "Glisați între detalii foto",
      "Vedeți detaliile fotografiei următoare cu o glisare.",
    ),
    postQuantum: (
      "Criptare post-cuantică",
      "Distribuirea, conectarea și difuzarea sunt acum pregătite pentru calculatoarele cuantice.",
    ),
    battery: (
      "Consumă mai puțină baterie",
      "Ente folosește mai puțină energie când nu atingeți ecranul.",
    ),
  ),
  "ru": ChangeLogStrings(
    giftStorage: "Подарить бесплатное хранилище",
    signUp: "Зарегистрироваться в Ente",
    tapToContinue: "Нажмите, чтобы продолжить",
    takeALook: "Посмотреть",
    more: "Также в этом обновлении",
    summary: "Воспоминания в видео, постквантовое шифрование и не только.",
    albumName: "Наш год",
    memoryVideos: (
      "Делитесь воспоминаниями в видео",
      "Превратите воспоминание в видео, которое можно отправить кому угодно.",
    ),
    placeMap: (
      "Посмотрите место на карте",
      "Откройте место и нажмите кнопку карты.",
    ),
    details: (
      "Листайте подробности фото",
      "Смотрите подробности следующего фото одним движением.",
    ),
    postQuantum: (
      "Постквантовое шифрование",
      "Обмен, вход и трансляция теперь готовы к появлению квантовых компьютеров.",
    ),
    battery: (
      "Бережёт батарею",
      "Ente тратит меньше энергии, когда вы не касаетесь экрана.",
    ),
  ),
  "sv": ChangeLogStrings(
    giftStorage: "Ge bort gratis lagring",
    signUp: "Registrera dig hos Ente",
    tapToContinue: "Tryck för att fortsätta",
    takeALook: "Ta en titt",
    more: "Också i den här uppdateringen",
    summary: "Minnen som videor, postkvantkryptering och mer.",
    albumName: "Vårt år",
    memoryVideos: (
      "Dela minnen som videor",
      "Gör ett minne till en video du kan skicka till vem som helst.",
    ),
    placeMap: (
      "Se en plats på kartan",
      "Öppna en plats och tryck på kartknappen.",
    ),
    details: (
      "Svep genom fotouppgifter",
      "Se uppgifterna för nästa foto med ett svep.",
    ),
    postQuantum: (
      "Postkvantkryptering",
      "Delning, inloggning och castning är nu redo för kvantdatorer.",
    ),
    battery: (
      "Snålare med batteriet",
      "Ente drar mindre ström när du inte rör skärmen.",
    ),
  ),
  "tr": ChangeLogStrings(
    giftStorage: "Ücretsiz depolama hediye edin",
    signUp: "Ente'ye kaydolun",
    tapToContinue: "Devam etmek için dokunun",
    takeALook: "Göz atın",
    more: "Bu güncellemede ayrıca",
    summary: "Video olarak anılar, kuantum sonrası şifreleme ve daha fazlası.",
    albumName: "Bizim yılımız",
    memoryVideos: (
      "Anıları video olarak paylaşın",
      "Bir anıyı herkese gönderebileceğiniz bir videoya dönüştürün.",
    ),
    placeMap: (
      "Bir yeri haritada görün",
      "Bir yeri açın ve harita düğmesine dokunun.",
    ),
    details: (
      "Fotoğraf ayrıntılarını kaydırın",
      "Sonraki fotoğrafın ayrıntılarını tek kaydırmayla görün.",
    ),
    postQuantum: (
      "Kuantum sonrası şifreleme",
      "Paylaşım, giriş ve yayınlama artık kuantum bilgisayarlara hazır.",
    ),
    battery: (
      "Pilinizi daha az harcar",
      "Ekrana dokunmadığınızda Ente daha az güç kullanır.",
    ),
  ),
  "uk": ChangeLogStrings(
    giftStorage: "Подарувати безплатне сховище",
    signUp: "Зареєструватися в Ente",
    tapToContinue: "Натисніть, щоб продовжити",
    takeALook: "Переглянути",
    more: "Також у цьому оновленні",
    summary: "Спогади як відео, постквантове шифрування та багато іншого.",
    albumName: "Наш рік",
    memoryVideos: (
      "Діліться спогадами як відео",
      "Перетворіть спогад на відео, яке можна надіслати будь-кому.",
    ),
    placeMap: (
      "Перегляньте місце на мапі",
      "Відкрийте місце й торкніться кнопки мапи.",
    ),
    details: (
      "Гортайте подробиці фото",
      "Дивіться подробиці наступного фото одним рухом.",
    ),
    postQuantum: (
      "Постквантове шифрування",
      "Обмін, вхід і трансляція тепер готові до появи квантових комп’ютерів.",
    ),
    battery: (
      "Береже батарею",
      "Ente витрачає менше енергії, коли ви не торкаєтеся екрана.",
    ),
  ),
  "vi": ChangeLogStrings(
    giftStorage: "Tặng dung lượng miễn phí",
    signUp: "Đăng ký Ente",
    tapToContinue: "Nhấn để tiếp tục",
    takeALook: "Xem thử",
    more: "Cũng có trong bản cập nhật này",
    summary: "Kỷ niệm dưới dạng video, mã hóa hậu lượng tử và nhiều hơn nữa.",
    albumName: "Năm của chúng ta",
    memoryVideos: (
      "Chia sẻ kỷ niệm dưới dạng video",
      "Biến kỷ niệm thành video để gửi cho bất kỳ ai.",
    ),
    placeMap: (
      "Xem địa điểm trên bản đồ",
      "Mở một địa điểm rồi chạm vào nút bản đồ.",
    ),
    details: (
      "Vuốt xem chi tiết ảnh",
      "Xem chi tiết của ảnh tiếp theo chỉ với một lần vuốt.",
    ),
    postQuantum: (
      "Mã hóa hậu lượng tử",
      "Việc chia sẻ, đăng nhập và phát lên TV giờ đã sẵn sàng cho máy tính lượng tử.",
    ),
    battery: (
      "Đỡ tốn pin hơn",
      "Ente dùng ít điện hơn khi bạn không chạm vào màn hình.",
    ),
  ),
  "zh_CN": ChangeLogStrings(
    giftStorage: "赠送免费存储空间",
    signUp: "注册 Ente",
    tapToContinue: "点击继续",
    takeALook: "去看看",
    more: "本次更新还有",
    summary: "将回忆变成视频、后量子加密，还有更多新功能。",
    albumName: "我们的一年",
    memoryVideos: ("将回忆分享为视频", "把回忆变成视频，发送给任何人。"),
    placeMap: ("在地图上查看地点", "打开一个地点，然后点按地图按钮。"),
    details: ("滑动查看照片详情", "轻轻一滑，即可查看下一张照片的详情。"),
    postQuantum: ("后量子加密", "共享、登录和投放现已为量子计算机时代做好准备。"),
    battery: ("更省电", "您不触碰屏幕时，Ente 耗电更少。"),
  ),
  "zh_TW": ChangeLogStrings(
    giftStorage: "贈送免費儲存空間",
    signUp: "註冊 Ente",
    tapToContinue: "輕點繼續",
    takeALook: "去看看",
    more: "本次更新還有",
    summary: "將回憶變成影片、後量子加密，還有更多新功能。",
    albumName: "我們的一年",
    memoryVideos: ("將回憶分享為影片", "把回憶變成影片，傳送給任何人。"),
    placeMap: ("在地圖上查看地點", "開啟一個地點，然後點按地圖按鈕。"),
    details: ("滑動查看照片詳細資料", "輕輕一滑，即可查看下一張照片的詳細資料。"),
    postQuantum: ("後量子加密", "分享、登入和投放現已為量子電腦時代做好準備。"),
    battery: ("更省電", "您不觸碰螢幕時，Ente 耗電更少。"),
  ),
};
