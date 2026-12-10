import "dart:ui";

class ChangeLogStrings {
  const ChangeLogStrings({
    required this.tapToContinue,
    required this.takeALook,
    required this.giftStorage,
    required this.signUp,
    required this.more,
    required this.summary,
    required this.map,
    required this.pictureInPicture,
    required this.approval,
    required this.sharedUploads,
    required this.freeUpSpace,
    required this.backupStatus,
    required this.subscriptionHelp,
  });

  final String tapToContinue;
  final String takeALook;
  final String giftStorage;
  final String signUp;
  final String more;
  final String summary;
  final (String, String) map;
  final (String, String) pictureInPicture;
  final (String, String) approval;
  final (String, String) sharedUploads;
  final (String, String) freeUpSpace;
  final (String, String) backupStatus;
  final (String, String) subscriptionHelp;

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
    summary:
        "Explore your map by place, watch videos in picture in picture, and more.",
    map: (
      "Explore your map",
      "Jump to any country or city and see the photos you took there.",
    ),
    pictureInPicture: (
      "Picture in picture",
      "Keep a video playing while you use other apps.",
    ),
    approval: (
      "Review guest uploads",
      "Approve or reject public link uploads before others see them.",
    ),
    sharedUploads: (
      "Shared album uploads",
      "See progress as your photos are added.",
    ),
    freeUpSpace: ("Free up space", "Clearing backed-up photos is faster."),
    backupStatus: ("Backup status", "A clearer view of each upload."),
    subscriptionHelp: ("Subscription help", "Answers about plans and billing."),
  ),
  "ca": ChangeLogStrings(
    giftStorage: "Regala emmagatzematge gratuït",
    signUp: "Registra't a Ente",
    tapToContinue: "Toca per continuar",
    takeALook: "Fes-hi un cop d'ull",
    more: "També en aquesta actualització",
    summary:
        "Explora el teu mapa per llocs, mira vídeos en imatge sobre imatge i molt més.",
    map: (
      "Explora el teu mapa",
      "Salta a qualsevol país o ciutat i mira les fotos que hi vas fer.",
    ),
    pictureInPicture: (
      "Imatge sobre imatge",
      "Continua veient un vídeo mentre fas servir altres aplicacions.",
    ),
    approval: (
      "Revisa les pujades dels convidats",
      "Aprova o rebutja les pujades fetes amb l'enllaç públic abans que les vegin els altres.",
    ),
    sharedUploads: (
      "Pujades a àlbums compartits",
      "Segueix el progrés mentre s'afegeixen les fotos.",
    ),
    freeUpSpace: (
      "Allibera espai",
      "Esborrar les fotos amb còpia de seguretat és més ràpid.",
    ),
    backupStatus: (
      "Estat de la còpia de seguretat",
      "Una vista més clara de cada pujada.",
    ),
    subscriptionHelp: (
      "Ajuda amb la subscripció",
      "Respostes sobre plans i facturació.",
    ),
  ),
  "cs": ChangeLogStrings(
    giftStorage: "Darujte úložiště zdarma",
    signUp: "Zaregistrujte se do Ente",
    tapToContinue: "Klepnutím pokračujte",
    takeALook: "Podívejte se",
    more: "Také v této aktualizaci",
    summary:
        "Prozkoumejte mapu podle míst, sledujte videa v režimu obraz v obraze a mnoho dalšího.",
    map: (
      "Prozkoumejte svou mapu",
      "Přejděte na libovolnou zemi či město a prohlédněte si tamní fotky.",
    ),
    pictureInPicture: (
      "Obraz v obraze",
      "Nechte video hrát, zatímco používáte jiné aplikace.",
    ),
    approval: (
      "Kontrolujte soubory od hostů",
      "Schvalte nebo odmítněte soubory nahrané přes veřejný odkaz, než je uvidí ostatní.",
    ),
    sharedUploads: (
      "Nahrávání do sdílených alb",
      "Sledujte průběh přidávání fotek.",
    ),
    freeUpSpace: (
      "Uvolnit místo",
      "Odstranění zálohovaných fotek je rychlejší.",
    ),
    backupStatus: (
      "Stav zálohování",
      "Přehlednější zobrazení každého nahrávání.",
    ),
    subscriptionHelp: (
      "Nápověda k předplatnému",
      "Odpovědi k tarifům a platbám.",
    ),
  ),
  "de": ChangeLogStrings(
    giftStorage: "Gratis-Speicher verschenken",
    signUp: "Bei Ente registrieren",
    tapToContinue: "Zum Fortfahren antippen",
    takeALook: "Ansehen",
    more: "Außerdem in diesem Update",
    summary:
        "Entdecke deine Karte nach Orten, schau Videos im Bild-im-Bild-Modus und mehr.",
    map: (
      "Entdecke deine Karte",
      "Springe direkt zu einem Land oder einer Stadt und sieh dir deine Fotos von dort an.",
    ),
    pictureInPicture: (
      "Bild im Bild",
      "Lass ein Video weiterlaufen, während du andere Apps nutzt.",
    ),
    approval: (
      "Gast-Uploads überprüfen",
      "Gib Uploads über den öffentlichen Link frei oder lehne sie ab, bevor andere sie sehen.",
    ),
    sharedUploads: (
      "Uploads in geteilten Alben",
      "Sieh den Fortschritt beim Hinzufügen deiner Fotos.",
    ),
    freeUpSpace: (
      "Speicherplatz freigeben",
      "Gesicherte Fotos werden schneller entfernt.",
    ),
    backupStatus: ("Sicherungsstatus", "Ein klarerer Blick auf jeden Upload."),
    subscriptionHelp: (
      "Hilfe zum Abonnement",
      "Antworten zu Tarifen und Abrechnung.",
    ),
  ),
  "es": ChangeLogStrings(
    giftStorage: "Regala almacenamiento gratis",
    signUp: "Regístrate en Ente",
    tapToContinue: "Toca para continuar",
    takeALook: "Echa un vistazo",
    more: "También en esta actualización",
    summary:
        "Explora tu mapa por lugares, mira vídeos en imagen en imagen y mucho más.",
    map: (
      "Explora tu mapa",
      "Salta a cualquier país o ciudad y mira las fotos que hiciste allí.",
    ),
    pictureInPicture: (
      "Imagen en imagen",
      "Sigue viendo un vídeo mientras usas otras apps.",
    ),
    approval: (
      "Revisa las subidas de invitados",
      "Aprueba o rechaza las subidas hechas con el enlace público antes de que otros las vean.",
    ),
    sharedUploads: (
      "Subidas a álbumes compartidos",
      "Sigue el progreso mientras se añaden tus fotos.",
    ),
    freeUpSpace: (
      "Liberar espacio",
      "Borrar las fotos con copia de seguridad es más rápido.",
    ),
    backupStatus: (
      "Estado de la copia de seguridad",
      "Una vista más clara de cada subida.",
    ),
    subscriptionHelp: (
      "Ayuda con la suscripción",
      "Respuestas sobre planes y facturación.",
    ),
  ),
  "fr": ChangeLogStrings(
    giftStorage: "Offrez du stockage gratuit",
    signUp: "Inscrivez-vous à Ente",
    tapToContinue: "Appuyez pour continuer",
    takeALook: "Jetez un œil",
    more: "Aussi dans cette mise à jour",
    summary:
        "Explorez votre carte par lieu, regardez vos vidéos en image dans l’image, et plus encore.",
    map: (
      "Explorez votre carte",
      "Accédez au pays ou à la ville de votre choix et voyez les photos que vous y avez prises.",
    ),
    pictureInPicture: (
      "Image dans l’image",
      "Gardez une vidéo à l’écran pendant que vous utilisez d’autres applis.",
    ),
    approval: (
      "Vérifiez les ajouts des invités",
      "Approuvez ou refusez les ajouts faits via le lien public avant que les autres les voient.",
    ),
    sharedUploads: (
      "Ajouts aux albums partagés",
      "Suivez la progression de l’ajout de vos photos.",
    ),
    freeUpSpace: (
      "Libérer de l’espace",
      "Supprimer les photos sauvegardées est plus rapide.",
    ),
    backupStatus: (
      "État de la sauvegarde",
      "Une vue plus claire de chaque envoi.",
    ),
    subscriptionHelp: (
      "Aide sur l’abonnement",
      "Des réponses sur les forfaits et la facturation.",
    ),
  ),
  "id": ChangeLogStrings(
    giftStorage: "Hadiahkan penyimpanan gratis",
    signUp: "Daftar ke Ente",
    tapToContinue: "Ketuk untuk melanjutkan",
    takeALook: "Coba lihat",
    more: "Juga di pembaruan ini",
    summary:
        "Jelajahi peta berdasarkan tempat, tonton video dalam mode gambar dalam gambar, dan lainnya.",
    map: (
      "Jelajahi peta kamu",
      "Lompat ke negara atau kota mana pun dan lihat foto yang kamu ambil di sana.",
    ),
    pictureInPicture: (
      "Gambar dalam gambar",
      "Biarkan video tetap diputar saat kamu memakai aplikasi lain.",
    ),
    approval: (
      "Tinjau unggahan tamu",
      "Setujui atau tolak unggahan dari tautan publik sebelum dilihat orang lain.",
    ),
    sharedUploads: (
      "Unggahan album bersama",
      "Lihat progres saat fotomu ditambahkan.",
    ),
    freeUpSpace: (
      "Bersihkan ruang",
      "Menghapus foto yang sudah dicadangkan kini lebih cepat.",
    ),
    backupStatus: (
      "Status pencadangan",
      "Tampilan tiap unggahan yang lebih jelas.",
    ),
    subscriptionHelp: (
      "Bantuan langganan",
      "Jawaban seputar paket dan tagihan.",
    ),
  ),
  "it": ChangeLogStrings(
    giftStorage: "Regala spazio gratuito",
    signUp: "Iscriviti a Ente",
    tapToContinue: "Tocca per continuare",
    takeALook: "Dai un’occhiata",
    more: "Anche in questo aggiornamento",
    summary:
        "Esplora la tua mappa per luogo, guarda i video in Picture in picture e altro ancora.",
    map: (
      "Esplora la tua mappa",
      "Passa a qualsiasi paese o città e guarda le foto che hai scattato lì.",
    ),
    pictureInPicture: (
      "Picture in picture",
      "Continua a guardare un video mentre usi altre app.",
    ),
    approval: (
      "Controlla i caricamenti degli ospiti",
      "Approva o rifiuta i caricamenti dal link pubblico prima che gli altri li vedano.",
    ),
    sharedUploads: (
      "Caricamenti negli album condivisi",
      "Segui l’avanzamento mentre le foto vengono aggiunte.",
    ),
    freeUpSpace: (
      "Libera spazio",
      "Rimuovere le foto già salvate è più veloce.",
    ),
    backupStatus: ("Stato backup", "Una vista più chiara di ogni caricamento."),
    subscriptionHelp: (
      "Aiuto sull’abbonamento",
      "Risposte su piani e fatturazione.",
    ),
  ),
  "ja": ChangeLogStrings(
    giftStorage: "無料ストレージを贈る",
    signUp: "Enteに登録",
    tapToContinue: "タップして続行",
    takeALook: "見てみる",
    more: "今回のアップデートではほかにも",
    summary: "地図を場所ごとに探索したり、ピクチャ・イン・ピクチャで動画を見たりできるようになりました。",
    map: ("あなたの地図を探索", "国や都市を選んで、そこで撮った写真を見られます。"),
    pictureInPicture: ("ピクチャ・イン・ピクチャ", "ほかのアプリを使いながら動画を再生できます。"),
    approval: ("ゲストのアップロードを確認", "公開リンクからのアップロードを、ほかの人に表示される前に承認または拒否できます。"),
    sharedUploads: ("共有アルバムへのアップロード", "写真の追加状況を確認できます。"),
    freeUpSpace: ("スペースを解放する", "バックアップ済みの写真をより速く削除できます。"),
    backupStatus: ("バックアップの状態", "各アップロードがより分かりやすくなりました。"),
    subscriptionHelp: ("サブスクリプションのヘルプ", "プランと請求についての回答です。"),
  ),
  "ko": ChangeLogStrings(
    giftStorage: "무료 저장 공간 선물하기",
    signUp: "Ente 가입하기",
    tapToContinue: "계속하려면 누르세요",
    takeALook: "살펴보기",
    more: "이번 업데이트의 다른 소식",
    summary: "장소별로 지도를 둘러보고, 화면 속 화면으로 동영상을 보는 등 새로운 기능을 만나 보세요.",
    map: ("내 지도 둘러보기", "원하는 나라나 도시로 이동해 그곳에서 찍은 사진을 확인하세요."),
    pictureInPicture: ("화면 속 화면", "다른 앱을 쓰는 동안에도 동영상을 계속 재생할 수 있어요."),
    approval: ("게스트 업로드 검토", "공개 링크로 올라온 항목을 다른 사람이 보기 전에 승인하거나 거절하세요."),
    sharedUploads: ("공유 앨범 업로드", "사진이 추가되는 진행 상황을 볼 수 있어요."),
    freeUpSpace: ("공간 확보", "백업된 사진을 더 빨리 지울 수 있어요."),
    backupStatus: ("백업 상태", "각 업로드 상태를 한눈에 보기 쉬워졌어요."),
    subscriptionHelp: ("구독 도움말", "요금제와 결제에 대한 안내예요."),
  ),
  "nl": ChangeLogStrings(
    giftStorage: "Geef gratis opslag cadeau",
    signUp: "Registreer bij Ente",
    tapToContinue: "Tik om door te gaan",
    takeALook: "Neem een kijkje",
    more: "Ook in deze update",
    summary:
        "Verken je kaart per plek, kijk video's in beeld-in-beeld en meer.",
    map: (
      "Verken je kaart",
      "Spring naar een land of stad naar keuze en bekijk de foto's die je daar hebt gemaakt.",
    ),
    pictureInPicture: (
      "Beeld-in-beeld",
      "Laat een video doorspelen terwijl je andere apps gebruikt.",
    ),
    approval: (
      "Controleer uploads van gasten",
      "Keur uploads via de openbare link goed of af voordat anderen ze zien.",
    ),
    sharedUploads: (
      "Uploads naar gedeelde albums",
      "Zie de voortgang terwijl je foto's worden toegevoegd.",
    ),
    freeUpSpace: (
      "Ruimte vrijmaken",
      "Geback-upte foto's verwijderen gaat sneller.",
    ),
    backupStatus: ("Back-up status", "Een duidelijker beeld van elke upload."),
    subscriptionHelp: (
      "Hulp bij je abonnement",
      "Antwoorden over abonnementen en betaling.",
    ),
  ),
  "no": ChangeLogStrings(
    giftStorage: "Gi bort gratis lagring",
    signUp: "Registrer deg hos Ente",
    tapToContinue: "Trykk for å fortsette",
    takeALook: "Ta en titt",
    more: "Også i denne oppdateringen",
    summary:
        "Utforsk kartet ditt etter sted, se videoer i bilde-i-bilde og mer.",
    map: (
      "Utforsk kartet ditt",
      "Hopp til et land eller en by, og se bildene du tok der.",
    ),
    pictureInPicture: (
      "Bilde-i-bilde",
      "La en video fortsette å spille mens du bruker andre apper.",
    ),
    approval: (
      "Se gjennom opplastinger fra gjester",
      "Godkjenn eller avvis opplastinger via offentlig lenke før andre ser dem.",
    ),
    sharedUploads: (
      "Opplastinger til delte album",
      "Se fremdriften mens bildene dine legges til.",
    ),
    freeUpSpace: (
      "Frigjør lagringsplass",
      "Det går raskere å fjerne sikkerhetskopierte bilder.",
    ),
    backupStatus: (
      "Status for sikkerhetskopi",
      "En tydeligere oversikt over hver opplasting.",
    ),
    subscriptionHelp: ("Hjelp med abonnement", "Svar om planer og betaling."),
  ),
  "pl": ChangeLogStrings(
    giftStorage: "Podaruj darmową przestrzeń",
    signUp: "Zarejestruj się w Ente",
    tapToContinue: "Naciśnij, aby kontynuować",
    takeALook: "Rzuć okiem",
    more: "Także w tej aktualizacji",
    summary:
        "Odkrywaj mapę według miejsc, oglądaj filmy w trybie obraz w obrazie i nie tylko.",
    map: (
      "Odkrywaj swoją mapę",
      "Przejdź do dowolnego kraju lub miasta i zobacz zrobione tam zdjęcia.",
    ),
    pictureInPicture: (
      "Obraz w obrazie",
      "Oglądaj film dalej, korzystając z innych aplikacji.",
    ),
    approval: (
      "Sprawdzaj zdjęcia od gości",
      "Zatwierdzaj lub odrzucaj pliki przesłane przez publiczny link, zanim zobaczą je inni.",
    ),
    sharedUploads: (
      "Przesyłanie do udostępnionych albumów",
      "Zobacz postęp dodawania Twoich zdjęć.",
    ),
    freeUpSpace: (
      "Zwolnij miejsce",
      "Usuwanie zdjęć z kopią zapasową jest szybsze.",
    ),
    backupStatus: (
      "Status kopii zapasowej",
      "Czytelniejszy widok każdego przesyłania.",
    ),
    subscriptionHelp: (
      "Pomoc dotycząca subskrypcji",
      "Odpowiedzi na temat planów i płatności.",
    ),
  ),
  "pt_BR": ChangeLogStrings(
    giftStorage: "Dê armazenamento grátis",
    signUp: "Cadastre-se no Ente",
    tapToContinue: "Toque para continuar",
    takeALook: "Dê uma olhada",
    more: "Também nesta atualização",
    summary:
        "Explore seu mapa por lugar, assista a vídeos em picture in picture e muito mais.",
    map: (
      "Explore seu mapa",
      "Vá direto a qualquer país ou cidade e veja as fotos que você tirou lá.",
    ),
    pictureInPicture: (
      "Picture in picture",
      "Mantenha um vídeo tocando enquanto usa outros apps.",
    ),
    approval: (
      "Revise envios de convidados",
      "Aprove ou rejeite envios feitos pelo link público antes que outras pessoas vejam.",
    ),
    sharedUploads: (
      "Envios para álbuns compartilhados",
      "Veja o progresso enquanto suas fotos são adicionadas.",
    ),
    freeUpSpace: (
      "Liberar espaço",
      "Remover fotos já salvas ficou mais rápido.",
    ),
    backupStatus: ("Estado do backup", "Uma visão mais clara de cada envio."),
    subscriptionHelp: (
      "Ajuda com a assinatura",
      "Respostas sobre planos e cobrança.",
    ),
  ),
  "pt_PT": ChangeLogStrings(
    giftStorage: "Ofereça armazenamento grátis",
    signUp: "Registe-se no Ente",
    tapToContinue: "Toque para continuar",
    takeALook: "Dê uma vista de olhos",
    more: "Também nesta atualização",
    summary:
        "Explore o seu mapa por local, veja vídeos em picture in picture e muito mais.",
    map: (
      "Explore o seu mapa",
      "Vá diretamente a qualquer país ou cidade e veja as fotos que tirou lá.",
    ),
    pictureInPicture: (
      "Picture in picture",
      "Mantenha um vídeo a reproduzir enquanto usa outras apps.",
    ),
    approval: (
      "Reveja envios de convidados",
      "Aprove ou rejeite envios feitos pela ligação pública antes de outras pessoas os verem.",
    ),
    sharedUploads: (
      "Envios para álbuns partilhados",
      "Veja o progresso enquanto as suas fotos são adicionadas.",
    ),
    freeUpSpace: (
      "Libertar espaço",
      "Remover fotos já guardadas é mais rápido.",
    ),
    backupStatus: (
      "Status da cópia de segurança",
      "Uma vista mais clara de cada envio.",
    ),
    subscriptionHelp: (
      "Ajuda com a subscrição",
      "Respostas sobre planos e faturação.",
    ),
  ),
  "ro": ChangeLogStrings(
    giftStorage: "Oferiți spațiu gratuit",
    signUp: "Înregistrați-vă la Ente",
    tapToContinue: "Atingeți pentru a continua",
    takeALook: "Aruncați o privire",
    more: "Tot în această actualizare",
    summary:
        "Explorați harta după loc, urmăriți videoclipuri în picture in picture și multe altele.",
    map: (
      "Explorați harta",
      "Treceți direct la orice țară sau oraș și vedeți fotografiile făcute acolo.",
    ),
    pictureInPicture: (
      "Picture in picture",
      "Lăsați un videoclip să ruleze în timp ce folosiți alte aplicații.",
    ),
    approval: (
      "Verificați încărcările invitaților",
      "Aprobați sau respingeți încărcările prin linkul public înainte ca alții să le vadă.",
    ),
    sharedUploads: (
      "Încărcări în albume partajate",
      "Vedeți progresul în timp ce fotografiile sunt adăugate.",
    ),
    freeUpSpace: (
      "Eliberați spațiu",
      "Ștergerea fotografiilor salvate este mai rapidă.",
    ),
    backupStatus: (
      "Stare copie de rezervă",
      "O imagine mai clară a fiecărei încărcări.",
    ),
    subscriptionHelp: (
      "Ajutor pentru abonament",
      "Răspunsuri despre planuri și facturare.",
    ),
  ),
  "ru": ChangeLogStrings(
    giftStorage: "Подарить бесплатное хранилище",
    signUp: "Зарегистрироваться в Ente",
    tapToContinue: "Нажмите, чтобы продолжить",
    takeALook: "Посмотреть",
    more: "Также в этом обновлении",
    summary:
        "Исследуйте карту по местам, смотрите видео в режиме «картинка в картинке» и не только.",
    map: (
      "Исследуйте свою карту",
      "Переходите к любой стране или городу и смотрите снятые там фото.",
    ),
    pictureInPicture: (
      "Картинка в картинке",
      "Видео продолжает воспроизводиться, пока вы пользуетесь другими приложениями.",
    ),
    approval: (
      "Проверяйте загрузки гостей",
      "Одобряйте или отклоняйте загрузки по публичной ссылке, прежде чем их увидят другие.",
    ),
    sharedUploads: (
      "Загрузки в общие альбомы",
      "Следите за ходом добавления ваших фото.",
    ),
    freeUpSpace: (
      "Освободить место",
      "Удаление сохранённых фото стало быстрее.",
    ),
    backupStatus: (
      "Статус резервного копирования",
      "Более понятный вид каждой загрузки.",
    ),
    subscriptionHelp: ("Помощь с подпиской", "Ответы о тарифах и оплате."),
  ),
  "sv": ChangeLogStrings(
    giftStorage: "Ge bort gratis lagring",
    signUp: "Registrera dig hos Ente",
    tapToContinue: "Tryck för att fortsätta",
    takeALook: "Ta en titt",
    more: "Också i den här uppdateringen",
    summary:
        "Utforska din karta efter plats, titta på videor i bild-i-bild och mer.",
    map: (
      "Utforska din karta",
      "Hoppa till ett land eller en stad och se fotona du tog där.",
    ),
    pictureInPicture: (
      "Bild-i-bild",
      "Låt en video fortsätta spelas medan du använder andra appar.",
    ),
    approval: (
      "Granska gästers uppladdningar",
      "Godkänn eller avvisa uppladdningar via offentlig länk innan andra ser dem.",
    ),
    sharedUploads: (
      "Uppladdningar till delade album",
      "Se förloppet medan dina foton läggs till.",
    ),
    freeUpSpace: (
      "Frigör utrymme",
      "Det går snabbare att ta bort säkerhetskopierade foton.",
    ),
    backupStatus: (
      "Säkerhetskopieringsstatus",
      "En tydligare bild av varje uppladdning.",
    ),
    subscriptionHelp: ("Hjälp med abonnemang", "Svar om planer och betalning."),
  ),
  "tr": ChangeLogStrings(
    giftStorage: "Ücretsiz depolama hediye edin",
    signUp: "Ente'ye kaydolun",
    tapToContinue: "Devam etmek için dokunun",
    takeALook: "Göz atın",
    more: "Bu güncellemede ayrıca",
    summary:
        "Haritanızı yere göre keşfedin, videoları resim içinde resim modunda izleyin ve daha fazlası.",
    map: (
      "Haritanızı keşfedin",
      "Dilediğiniz ülkeye veya şehre gidin ve orada çektiğiniz fotoğrafları görün.",
    ),
    pictureInPicture: (
      "Resim içinde resim",
      "Başka uygulamaları kullanırken videonuz oynatılmaya devam etsin.",
    ),
    approval: (
      "Misafir yüklemelerini inceleyin",
      "Herkese açık bağlantıyla yüklenenleri başkaları görmeden önce onaylayın veya reddedin.",
    ),
    sharedUploads: (
      "Paylaşılan albüm yüklemeleri",
      "Fotoğraflarınız eklenirken ilerlemeyi görün.",
    ),
    freeUpSpace: (
      "Cihaz alanını boşaltın",
      "Yedeklenen fotoğrafları silmek artık daha hızlı.",
    ),
    backupStatus: ("Yedekleme durumu", "Her yüklemenin daha net görünümü."),
    subscriptionHelp: (
      "Abonelik yardımı",
      "Planlar ve faturalandırma hakkında yanıtlar.",
    ),
  ),
  "uk": ChangeLogStrings(
    giftStorage: "Подарувати безплатне сховище",
    signUp: "Зареєструватися в Ente",
    tapToContinue: "Натисніть, щоб продовжити",
    takeALook: "Переглянути",
    more: "Також у цьому оновленні",
    summary:
        "Досліджуйте мапу за місцями, дивіться відео в режимі «картинка в картинці» та багато іншого.",
    map: (
      "Досліджуйте свою мапу",
      "Переходьте до будь-якої країни чи міста й переглядайте зроблені там фото.",
    ),
    pictureInPicture: (
      "Картинка в картинці",
      "Відео продовжує відтворюватися, поки ви користуєтеся іншими застосунками.",
    ),
    approval: (
      "Перевіряйте завантаження гостей",
      "Схвалюйте або відхиляйте завантаження за публічним посиланням, перш ніж їх побачать інші.",
    ),
    sharedUploads: (
      "Завантаження до спільних альбомів",
      "Стежте за перебігом додавання ваших фото.",
    ),
    freeUpSpace: (
      "Звільнити місце",
      "Видалення збережених фото стало швидшим.",
    ),
    backupStatus: (
      "Стан резервного копіювання",
      "Зрозуміліший вигляд кожного завантаження.",
    ),
    subscriptionHelp: (
      "Допомога з передплатою",
      "Відповіді про тарифи й оплату.",
    ),
  ),
  "vi": ChangeLogStrings(
    giftStorage: "Tặng dung lượng miễn phí",
    signUp: "Đăng ký Ente",
    tapToContinue: "Nhấn để tiếp tục",
    takeALook: "Xem thử",
    more: "Cũng có trong bản cập nhật này",
    summary:
        "Khám phá bản đồ theo địa điểm, xem video ở chế độ hình trong hình và nhiều hơn nữa.",
    map: (
      "Khám phá bản đồ của bạn",
      "Chuyển đến bất kỳ quốc gia hay thành phố nào và xem ảnh bạn đã chụp ở đó.",
    ),
    pictureInPicture: (
      "Hình trong hình",
      "Tiếp tục phát video khi bạn dùng ứng dụng khác.",
    ),
    approval: (
      "Xem lại ảnh khách tải lên",
      "Chấp nhận hoặc từ chối ảnh tải lên qua liên kết công khai trước khi người khác nhìn thấy.",
    ),
    sharedUploads: (
      "Tải lên album chia sẻ",
      "Xem tiến trình khi ảnh của bạn được thêm vào.",
    ),
    freeUpSpace: ("Giải phóng dung lượng", "Xóa ảnh đã sao lưu nhanh hơn."),
    backupStatus: ("Trạng thái sao lưu", "Xem từng lượt tải lên rõ ràng hơn."),
    subscriptionHelp: (
      "Trợ giúp về gói đăng ký",
      "Giải đáp về gói và thanh toán.",
    ),
  ),
  "zh_CN": ChangeLogStrings(
    giftStorage: "赠送免费存储空间",
    signUp: "注册 Ente",
    tapToContinue: "点击继续",
    takeALook: "去看看",
    more: "本次更新还有",
    summary: "按地点探索地图，以画中画观看视频，还有更多新功能。",
    map: ("探索您的地图", "前往任意国家或城市，查看您在那里拍摄的照片。"),
    pictureInPicture: ("画中画", "使用其他应用时继续播放视频。"),
    approval: ("审核访客上传", "在其他人看到之前，批准或拒绝通过公开链接上传的内容。"),
    sharedUploads: ("共享相册上传", "查看照片的添加进度。"),
    freeUpSpace: ("释放空间", "清理已备份照片的速度更快。"),
    backupStatus: ("备份状态", "更清晰地查看每项上传。"),
    subscriptionHelp: ("订阅帮助", "有关方案和账单的解答。"),
  ),
  "zh_TW": ChangeLogStrings(
    giftStorage: "贈送免費儲存空間",
    signUp: "註冊 Ente",
    tapToContinue: "輕點繼續",
    takeALook: "去看看",
    more: "本次更新還有",
    summary: "依地點探索地圖，以子母畫面觀看影片，還有更多新功能。",
    map: ("探索您的地圖", "前往任何國家或城市，查看您在那裡拍攝的照片。"),
    pictureInPicture: ("子母畫面", "使用其他應用程式時繼續播放影片。"),
    approval: ("審核訪客上傳", "在其他人看到之前，核准或拒絕透過公開連結上傳的內容。"),
    sharedUploads: ("共享相簿上傳", "查看照片的加入進度。"),
    freeUpSpace: ("釋放空間", "清理已備份照片的速度更快。"),
    backupStatus: ("備份狀態", "更清楚地查看每項上傳。"),
    subscriptionHelp: ("訂閱說明", "有關方案和帳單的解答。"),
  ),
};
