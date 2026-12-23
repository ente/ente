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
    summary:
        "Comparteix records com a vídeos, obtén xifratge postquàntic i molt més.",
    albumName: "El nostre any",
    memoryVideos: (
      "Records com a vídeos",
      "Converteix un record en un vídeo per compartir.",
    ),
    placeMap: ("Mira un lloc al mapa", "Obre un lloc i toca el botó del mapa."),
    details: (
      "Llisca entre detalls de fotos",
      "No cal tancar-ne una per veure la següent.",
    ),
    postQuantum: (
      "Xifratge postquàntic",
      "La compartició, l'inici de sessió i la transmissió ja estan preparats per als ordinadors quàntics.",
    ),
    battery: (
      "Gasta menys bateria",
      "Ente consumeix menys energia quan el deixes obert.",
    ),
  ),
  "cs": ChangeLogStrings(
    giftStorage: "Darujte úložiště zdarma",
    signUp: "Zaregistrujte se do Ente",
    tapToContinue: "Klepnutím pokračujte",
    takeALook: "Podívejte se",
    more: "Také v této aktualizaci",
    summary:
        "Sdílejte vzpomínky jako videa, získejte postkvantové šifrování a mnoho dalšího.",
    albumName: "Náš rok",
    memoryVideos: (
      "Vzpomínky jako videa",
      "Proměňte vzpomínku ve video ke sdílení.",
    ),
    placeMap: (
      "Zobrazte si místo na mapě",
      "Otevřete místo a klepněte na tlačítko mapy.",
    ),
    details: (
      "Přejíždějte mezi detaily fotek",
      "Nemusíte zavřít aktuální, abyste viděli další.",
    ),
    postQuantum: (
      "Postkvantové šifrování",
      "Sdílení, přihlašování a přenášení jsou nyní připravena na kvantové počítače.",
    ),
    battery: (
      "Šetří baterii",
      "Ente spotřebuje méně energie, když zůstane otevřené.",
    ),
  ),
  "de": ChangeLogStrings(
    giftStorage: "Gratis-Speicher verschenken",
    signUp: "Bei Ente registrieren",
    tapToContinue: "Zum Fortfahren antippen",
    takeALook: "Ansehen",
    more: "Außerdem in diesem Update",
    summary:
        "Teile Erinnerungen als Videos, erhalte Post-Quanten-Verschlüsselung und mehr.",
    albumName: "Unser Jahr",
    memoryVideos: (
      "Erinnerungen als Videos",
      "Mach aus einer Erinnerung ein Video zum Teilen.",
    ),
    placeMap: (
      "Ort auf der Karte ansehen",
      "Öffne einen Ort und tippe auf das Kartensymbol.",
    ),
    details: (
      "Durch Fotodetails wischen",
      "Du musst sie nicht schließen, um die nächsten zu sehen.",
    ),
    postQuantum: (
      "Post-Quanten-Verschlüsselung",
      "Teilen, Anmelden und Übertragen sind jetzt bereit für Quantencomputer.",
    ),
    battery: (
      "Schont deinen Akku",
      "Ente verbraucht weniger Strom, wenn die App geöffnet bleibt.",
    ),
  ),
  "es": ChangeLogStrings(
    giftStorage: "Regala almacenamiento gratis",
    signUp: "Regístrate en Ente",
    tapToContinue: "Toca para continuar",
    takeALook: "Echa un vistazo",
    more: "También en esta actualización",
    summary:
        "Comparte recuerdos como vídeos, obtén cifrado poscuántico y mucho más.",
    albumName: "Nuestro año",
    memoryVideos: (
      "Recuerdos como vídeos",
      "Convierte un recuerdo en un vídeo para compartir.",
    ),
    placeMap: (
      "Mira un lugar en el mapa",
      "Abre un lugar y toca el botón del mapa.",
    ),
    details: (
      "Desliza entre detalles de fotos",
      "No hace falta cerrar una para ver la siguiente.",
    ),
    postQuantum: (
      "Cifrado poscuántico",
      "El uso compartido, el inicio de sesión y la transmisión ya están listos para la computación cuántica.",
    ),
    battery: (
      "Gasta menos batería",
      "Ente consume menos energía cuando se deja abierto.",
    ),
  ),
  "fr": ChangeLogStrings(
    giftStorage: "Offrez du stockage gratuit",
    signUp: "Inscrivez-vous à Ente",
    tapToContinue: "Appuyez pour continuer",
    takeALook: "Jetez un œil",
    more: "Aussi dans cette mise à jour",
    summary:
        "Partagez vos souvenirs en vidéo, profitez du chiffrement post-quantique et plus encore.",
    albumName: "Notre année",
    memoryVideos: (
      "Souvenirs en vidéo",
      "Transformez un souvenir en vidéo à partager.",
    ),
    placeMap: (
      "Affichez un lieu sur la carte",
      "Ouvrez un lieu et appuyez sur le bouton de la carte.",
    ),
    details: (
      "Faites défiler les détails des photos",
      "Pas besoin d’en fermer une pour voir la suivante.",
    ),
    postQuantum: (
      "Chiffrement post-quantique",
      "Le partage, la connexion et la diffusion sont désormais prêts pour les ordinateurs quantiques.",
    ),
    battery: (
      "Ménage votre batterie",
      "Ente consomme moins d’énergie lorsqu’il reste ouvert.",
    ),
  ),
  "id": ChangeLogStrings(
    giftStorage: "Hadiahkan penyimpanan gratis",
    signUp: "Daftar ke Ente",
    tapToContinue: "Ketuk untuk melanjutkan",
    takeALook: "Coba lihat",
    more: "Juga di pembaruan ini",
    summary:
        "Bagikan kenangan sebagai video, dapatkan enkripsi pascakuantum, dan lainnya.",
    albumName: "Tahun kita",
    memoryVideos: (
      "Kenangan sebagai video",
      "Ubah kenangan menjadi video untuk dibagikan.",
    ),
    placeMap: ("Lihat tempat di peta", "Buka tempat, lalu ketuk tombol peta."),
    details: (
      "Geser untuk melihat rincian foto",
      "Tidak perlu menutup satu foto untuk melihat yang berikutnya.",
    ),
    postQuantum: (
      "Enkripsi pascakuantum",
      "Fitur berbagi, masuk, dan transmisi kini siap untuk era komputer kuantum.",
    ),
    battery: (
      "Lebih hemat baterai",
      "Ente memakai lebih sedikit daya saat dibiarkan terbuka.",
    ),
  ),
  "it": ChangeLogStrings(
    giftStorage: "Regala spazio gratuito",
    signUp: "Iscriviti a Ente",
    tapToContinue: "Tocca per continuare",
    takeALook: "Dai un’occhiata",
    more: "Anche in questo aggiornamento",
    summary:
        "Condividi i ricordi come video, ottieni la crittografia post-quantistica e altro ancora.",
    albumName: "Il nostro anno",
    memoryVideos: (
      "Ricordi come video",
      "Trasforma un ricordo in un video da condividere.",
    ),
    placeMap: (
      "Guarda un luogo sulla mappa",
      "Apri un luogo e tocca il pulsante della mappa.",
    ),
    details: (
      "Scorri i dettagli delle foto",
      "Non serve chiuderne una per vedere la successiva.",
    ),
    postQuantum: (
      "Crittografia post-quantistica",
      "Condivisione, accesso e trasmissione sono ora pronti per i computer quantistici.",
    ),
    battery: (
      "Consuma meno batteria",
      "Ente usa meno energia quando resta aperto.",
    ),
  ),
  "ja": ChangeLogStrings(
    giftStorage: "無料ストレージを贈る",
    signUp: "Enteに登録",
    tapToContinue: "タップして続行",
    takeALook: "見てみる",
    more: "今回のアップデートではほかにも",
    summary: "思い出を動画で共有、耐量子暗号への対応など、新機能をご紹介します。",
    albumName: "私たちの一年",
    memoryVideos: ("思い出を動画に", "思い出を動画にして共有できます。"),
    placeMap: ("場所を地図で見る", "場所を開いて、地図ボタンをタップします。"),
    details: ("写真の詳細をスワイプ", "閉じなくても次の写真の詳細を見られます。"),
    postQuantum: ("耐量子暗号", "共有、ログイン、キャストが量子コンピューターの時代に対応しました。"),
    battery: ("バッテリーにやさしく", "開いたままのとき、Enteの電力消費を抑えます。"),
  ),
  "ko": ChangeLogStrings(
    giftStorage: "무료 저장 공간 선물하기",
    signUp: "Ente 가입하기",
    tapToContinue: "계속하려면 누르세요",
    takeALook: "살펴보기",
    more: "이번 업데이트의 다른 소식",
    summary: "추억을 동영상으로 공유하고, 양자 내성 암호화 등 새로운 기능을 만나 보세요.",
    albumName: "우리의 한 해",
    memoryVideos: ("추억을 동영상으로", "추억을 공유할 수 있는 동영상으로 만들어 보세요."),
    placeMap: ("장소를 지도에서 보기", "장소를 열고 지도 버튼을 탭하세요."),
    details: ("사진 세부 정보 넘겨 보기", "닫지 않고도 다음 사진의 세부 정보를 볼 수 있어요."),
    postQuantum: ("양자 내성 암호화", "이제 공유, 로그인, 캐스트가 양자 컴퓨터 시대에 대비되어 있어요."),
    battery: ("배터리를 더 적게 사용", "Ente를 열어 두었을 때 전력을 덜 써요."),
  ),
  "nl": ChangeLogStrings(
    giftStorage: "Geef gratis opslag cadeau",
    signUp: "Registreer bij Ente",
    tapToContinue: "Tik om door te gaan",
    takeALook: "Neem een kijkje",
    more: "Ook in deze update",
    summary:
        "Deel herinneringen als video's, krijg post-quantumencryptie en meer.",
    albumName: "Ons jaar",
    memoryVideos: (
      "Herinneringen als video's",
      "Maak van een herinnering een video om te delen.",
    ),
    placeMap: (
      "Bekijk een plek op de kaart",
      "Open een plek en tik op de kaartknop.",
    ),
    details: (
      "Veeg door fotodetails",
      "Je hoeft de ene niet te sluiten om de volgende te zien.",
    ),
    postQuantum: (
      "Post-quantumencryptie",
      "Delen, inloggen en casten zijn nu klaar voor quantumcomputers.",
    ),
    battery: (
      "Zuiniger met je batterij",
      "Ente verbruikt minder stroom als de app open blijft staan.",
    ),
  ),
  "no": ChangeLogStrings(
    giftStorage: "Gi bort gratis lagring",
    signUp: "Registrer deg hos Ente",
    tapToContinue: "Trykk for å fortsette",
    takeALook: "Ta en titt",
    more: "Også i denne oppdateringen",
    summary: "Del minner som videoer, få postkvantekryptering og mer.",
    albumName: "Året vårt",
    memoryVideos: (
      "Minner som videoer",
      "Gjør et minne om til en video du kan dele.",
    ),
    placeMap: ("Se et sted på kartet", "Åpne et sted og trykk på kartknappen."),
    details: (
      "Sveip gjennom bildedetaljer",
      "Du trenger ikke å lukke ett bilde for å se det neste.",
    ),
    postQuantum: (
      "Postkvantekryptering",
      "Deling, innlogging og casting er nå klare for kvantedatamaskiner.",
    ),
    battery: (
      "Sparer batteri",
      "Ente bruker mindre strøm når appen står åpen.",
    ),
  ),
  "pl": ChangeLogStrings(
    giftStorage: "Podaruj darmową przestrzeń",
    signUp: "Zarejestruj się w Ente",
    tapToContinue: "Naciśnij, aby kontynuować",
    takeALook: "Rzuć okiem",
    more: "Także w tej aktualizacji",
    summary:
        "Udostępniaj wspomnienia jako filmy, zyskaj szyfrowanie postkwantowe i nie tylko.",
    albumName: "Nasz rok",
    memoryVideos: (
      "Wspomnienia jako filmy",
      "Zamień wspomnienie w film do udostępnienia.",
    ),
    placeMap: (
      "Zobacz miejsce na mapie",
      "Otwórz miejsce i stuknij przycisk mapy.",
    ),
    details: (
      "Przesuwaj między szczegółami zdjęć",
      "Nie musisz zamykać jednego, aby zobaczyć kolejne.",
    ),
    postQuantum: (
      "Szyfrowanie postkwantowe",
      "Udostępnianie, logowanie i przesyłanie na TV są już gotowe na erę komputerów kwantowych.",
    ),
    battery: (
      "Oszczędza baterię",
      "Ente zużywa mniej energii, gdy aplikacja pozostaje otwarta.",
    ),
  ),
  "pt_BR": ChangeLogStrings(
    giftStorage: "Dê armazenamento grátis",
    signUp: "Cadastre-se no Ente",
    tapToContinue: "Toque para continuar",
    takeALook: "Dê uma olhada",
    more: "Também nesta atualização",
    summary:
        "Compartilhe memórias como vídeos, tenha criptografia pós-quântica e muito mais.",
    albumName: "Nosso ano",
    memoryVideos: (
      "Memórias como vídeos",
      "Transforme uma memória em um vídeo para compartilhar.",
    ),
    placeMap: (
      "Veja um lugar no mapa",
      "Abra um lugar e toque no botão do mapa.",
    ),
    details: (
      "Deslize pelos detalhes das fotos",
      "Não precisa fechar uma para ver a próxima.",
    ),
    postQuantum: (
      "Criptografia pós-quântica",
      "O compartilhamento, o login e a transmissão agora estão prontos para os computadores quânticos.",
    ),
    battery: (
      "Gasta menos bateria",
      "O Ente usa menos energia quando fica aberto.",
    ),
  ),
  "pt_PT": ChangeLogStrings(
    giftStorage: "Ofereça armazenamento grátis",
    signUp: "Registe-se no Ente",
    tapToContinue: "Toque para continuar",
    takeALook: "Dê uma vista de olhos",
    more: "Também nesta atualização",
    summary:
        "Partilhe memórias como vídeos, obtenha encriptação pós-quântica e muito mais.",
    albumName: "O nosso ano",
    memoryVideos: (
      "Memórias como vídeos",
      "Transforme uma memória num vídeo para partilhar.",
    ),
    placeMap: (
      "Veja um local no mapa",
      "Abra um local e toque no botão do mapa.",
    ),
    details: (
      "Deslize pelos detalhes das fotos",
      "Não precisa de fechar uma para ver a seguinte.",
    ),
    postQuantum: (
      "Encriptação pós-quântica",
      "A partilha, o início de sessão e a transmissão estão agora prontos para os computadores quânticos.",
    ),
    battery: (
      "Gasta menos bateria",
      "O Ente usa menos energia quando fica aberto.",
    ),
  ),
  "ro": ChangeLogStrings(
    giftStorage: "Oferiți spațiu gratuit",
    signUp: "Înregistrați-vă la Ente",
    tapToContinue: "Atingeți pentru a continua",
    takeALook: "Aruncați o privire",
    more: "Tot în această actualizare",
    summary:
        "Distribuiți amintiri ca videoclipuri, beneficiați de criptare post-cuantică și multe altele.",
    albumName: "Anul nostru",
    memoryVideos: (
      "Amintiri ca videoclipuri",
      "Transformați o amintire într-un videoclip de distribuit.",
    ),
    placeMap: (
      "Vedeți un loc pe hartă",
      "Deschideți un loc și atingeți butonul hărții.",
    ),
    details: (
      "Glisați prin detaliile fotografiilor",
      "Nu trebuie să închideți una pentru a o vedea pe următoarea.",
    ),
    postQuantum: (
      "Criptare post-cuantică",
      "Distribuirea, conectarea și difuzarea sunt acum pregătite pentru calculatoarele cuantice.",
    ),
    battery: (
      "Consumă mai puțină baterie",
      "Ente folosește mai puțină energie când rămâne deschis.",
    ),
  ),
  "ru": ChangeLogStrings(
    giftStorage: "Подарить бесплатное хранилище",
    signUp: "Зарегистрироваться в Ente",
    tapToContinue: "Нажмите, чтобы продолжить",
    takeALook: "Посмотреть",
    more: "Также в этом обновлении",
    summary:
        "Делитесь воспоминаниями как видео, получите постквантовое шифрование и не только.",
    albumName: "Наш год",
    memoryVideos: (
      "Воспоминания в формате видео",
      "Превратите воспоминание в видео, которым можно поделиться.",
    ),
    placeMap: (
      "Посмотрите место на карте",
      "Откройте место и нажмите кнопку карты.",
    ),
    details: (
      "Листайте подробности фото",
      "Не нужно закрывать одно, чтобы посмотреть следующее.",
    ),
    postQuantum: (
      "Постквантовое шифрование",
      "Обмен, вход и трансляция теперь готовы к появлению квантовых компьютеров.",
    ),
    battery: (
      "Бережёт батарею",
      "Ente тратит меньше энергии, когда остаётся открытым.",
    ),
  ),
  "sv": ChangeLogStrings(
    giftStorage: "Ge bort gratis lagring",
    signUp: "Registrera dig hos Ente",
    tapToContinue: "Tryck för att fortsätta",
    takeALook: "Ta en titt",
    more: "Också i den här uppdateringen",
    summary: "Dela minnen som videor, få postkvantkryptering och mer.",
    albumName: "Vårt år",
    memoryVideos: (
      "Minnen som videor",
      "Gör ett minne till en video att dela.",
    ),
    placeMap: (
      "Se en plats på kartan",
      "Öppna en plats och tryck på kartknappen.",
    ),
    details: (
      "Svep genom fotouppgifter",
      "Du behöver inte stänga ett foto för att se nästa.",
    ),
    postQuantum: (
      "Postkvantkryptering",
      "Delning, inloggning och castning är nu redo för kvantdatorer.",
    ),
    battery: (
      "Snålare med batteriet",
      "Ente drar mindre ström när appen lämnas öppen.",
    ),
  ),
  "tr": ChangeLogStrings(
    giftStorage: "Ücretsiz depolama hediye edin",
    signUp: "Ente'ye kaydolun",
    tapToContinue: "Devam etmek için dokunun",
    takeALook: "Göz atın",
    more: "Bu güncellemede ayrıca",
    summary:
        "Anıları video olarak paylaşın, kuantum sonrası şifrelemeden yararlanın ve daha fazlası.",
    albumName: "Bizim yılımız",
    memoryVideos: (
      "Video olarak anılar",
      "Bir anıyı paylaşabileceğiniz bir videoya dönüştürün.",
    ),
    placeMap: (
      "Bir yeri haritada görün",
      "Bir yeri açın ve harita düğmesine dokunun.",
    ),
    details: (
      "Fotoğraf ayrıntıları arasında kaydırın",
      "Sonrakini görmek için birini kapatmanız gerekmez.",
    ),
    postQuantum: (
      "Kuantum sonrası şifreleme",
      "Paylaşım, giriş ve yayınlama artık kuantum bilgisayarlara hazır.",
    ),
    battery: (
      "Pilinizi daha az harcar",
      "Ente açık bırakıldığında daha az güç kullanır.",
    ),
  ),
  "uk": ChangeLogStrings(
    giftStorage: "Подарувати безплатне сховище",
    signUp: "Зареєструватися в Ente",
    tapToContinue: "Натисніть, щоб продовжити",
    takeALook: "Переглянути",
    more: "Також у цьому оновленні",
    summary:
        "Діліться спогадами як відео, отримайте постквантове шифрування та багато іншого.",
    albumName: "Наш рік",
    memoryVideos: (
      "Спогади як відео",
      "Перетворіть спогад на відео, яким можна поділитися.",
    ),
    placeMap: (
      "Перегляньте місце на мапі",
      "Відкрийте місце й торкніться кнопки мапи.",
    ),
    details: (
      "Гортайте подробиці фото",
      "Не потрібно закривати одне, щоб переглянути наступне.",
    ),
    postQuantum: (
      "Постквантове шифрування",
      "Обмін, вхід і трансляція тепер готові до появи квантових комп’ютерів.",
    ),
    battery: (
      "Береже батарею",
      "Ente витрачає менше енергії, коли залишається відкритим.",
    ),
  ),
  "vi": ChangeLogStrings(
    giftStorage: "Tặng dung lượng miễn phí",
    signUp: "Đăng ký Ente",
    tapToContinue: "Nhấn để tiếp tục",
    takeALook: "Xem thử",
    more: "Cũng có trong bản cập nhật này",
    summary:
        "Chia sẻ kỷ niệm dưới dạng video, có thêm mã hóa hậu lượng tử và nhiều hơn nữa.",
    albumName: "Năm của chúng ta",
    memoryVideos: (
      "Kỷ niệm dưới dạng video",
      "Biến kỷ niệm thành video để chia sẻ.",
    ),
    placeMap: (
      "Xem địa điểm trên bản đồ",
      "Mở một địa điểm rồi chạm vào nút bản đồ.",
    ),
    details: (
      "Vuốt xem chi tiết ảnh",
      "Không cần đóng ảnh này để xem ảnh tiếp theo.",
    ),
    postQuantum: (
      "Mã hóa hậu lượng tử",
      "Việc chia sẻ, đăng nhập và phát lên TV giờ đã sẵn sàng cho máy tính lượng tử.",
    ),
    battery: ("Đỡ tốn pin hơn", "Ente tiêu thụ ít năng lượng hơn khi để mở."),
  ),
  "zh_CN": ChangeLogStrings(
    giftStorage: "赠送免费存储空间",
    signUp: "注册 Ente",
    tapToContinue: "点击继续",
    takeALook: "去看看",
    more: "本次更新还有",
    summary: "将回忆分享为视频，获得后量子加密，还有更多新功能。",
    albumName: "我们的一年",
    memoryVideos: ("回忆视频", "把回忆变成视频，方便分享。"),
    placeMap: ("在地图上查看地点", "打开一个地点，然后点按地图按钮。"),
    details: ("滑动查看照片详情", "无需关闭当前详情，即可查看下一张。"),
    postQuantum: ("后量子加密", "共享、登录和投放现已为量子计算机时代做好准备。"),
    battery: ("更省电", "保持打开状态时，Ente 耗电更少。"),
  ),
  "zh_TW": ChangeLogStrings(
    giftStorage: "贈送免費儲存空間",
    signUp: "註冊 Ente",
    tapToContinue: "輕點繼續",
    takeALook: "去看看",
    more: "本次更新還有",
    summary: "將回憶分享為影片，獲得後量子加密，還有更多新功能。",
    albumName: "我們的一年",
    memoryVideos: ("回憶影片", "把回憶變成影片，方便分享。"),
    placeMap: ("在地圖上查看地點", "開啟一個地點，然後點按地圖按鈕。"),
    details: ("滑動查看照片詳細資料", "無需關閉目前詳細資料，即可查看下一張。"),
    postQuantum: ("後量子加密", "分享、登入和投放現已為量子電腦時代做好準備。"),
    battery: ("更省電", "保持開啟狀態時，Ente 耗電更少。"),
  ),
};
