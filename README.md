# Anitr — متابعة أنمي

تطبيق iOS أصلي (SwiftUI) لمتابعة الأنمي: قائمتك المحلية، اكتشاف أعمال جديدة عبر TMDB، ومزامنة مكتبتك مع Stremio — بدون أي خادم وسيط وبدون حساب خاص بالتطبيق.

> **المتطلبات:** iPhone أو iPad بنظام iOS / iPadOS 16.0 أو أحدث. للبناء: Xcode 15 أو أحدث (أدوات Swift 5.9+) على Mac، أو GitHub Actions كما هو موضّح أدناه — لا تحتاج Mac أصلًا إذا استخدمت GitHub Actions.

## ماذا يفعل التطبيق؟

- **قائمتي (محلية):** تتبّع ما تشاهده وما تخطط لمشاهدته وما أكملته، مع الحلقة الحالية والتقييم، وكل ذلك محفوظ على جهازك فقط.
- **اكتشاف (TMDB):** تصفّح وابحث في قاعدة The Movie Database عن الأنمي والمسلسلات، وأضف أي عمل إلى قائمتك. يستخدم التطبيق **مفتاح TMDB API الخاص بك** الذي تدخله بنفسك في الإعدادات — لا يوجد مفتاح مدمج في التطبيق.
- **ربط Stremio ومزامنة تلقائية:** اربط حساب Stremio من داخل التطبيق، فتتم مزامنة مكتبتك تلقائيًا. كشف ذكي للحلقة: لا تُحسب الحلقة الحالية مشاهدة إلا إذا وصلت 85% منها (أو علّمتها Stremio كمُشاهدة)، فلا ينحسب فتح الحلقة والخروج منها.
- **سجل لكل حلقة:** كل حلقة تُسجَّل بتاريخها ووقتها ومصدرها (يدوي/Stremio)، ويظهر في صفحة الأنمي وفي الإحصائيات.
- **الحلقة الجاية والتنبيهات:** يعرض آخر حلقة شاهدتها والتالية وهل نزلت (من مواعيد TMDB)، مع تنبيهات محلية عند نزول حلقة جديدة وتنبيه «نسيت أنمي؟» بعد أسبوعين من التوقف، وقسم «توقفت عنها من فترة» لنقلها لمتوقف أو تأجيل التذكير.
- **تصحيح المطابقة:** من صفحة الأنمي ابحث في TMDB واختر العمل الصحيح دون فقدان تقدمك أو تقييمك أو سجلّك.
- **مزامنة AniList وMyAnimeList:** سجّل دخولك داخل التطبيق من الإعدادات (OAuth عبر مخطط `anitr://`، والتوكنات في Keychain وتُجدّد تلقائيًا لـ MAL)، أو الصق Access Token يدويًا كخيار احتياطي، وارفع تقدمك وحالتك وتقييمك بضغطة.
  - MyAnimeList: أنشئ تطبيقًا من myanimelist.net/apiconfig بنوع **Other** وRedirect URL هو `anitr://oauth/mal`، ثم الصق Client ID في الإعدادات.
  - AniList: أنشئ عميلًا من anilist.co/settings/developer وRedirect URL هو `anitr://oauth/anilist`، ثم الصق Client ID في الإعدادات.
- **إحصائيات وإنجازات:** ملخص شهري وسنوي (حلقات، ساعات تقديرية، أكثر الأنواع)، سلسلة أيام متتالية، وإنجازات مثل ماراثون 10 حلقات في يوم.
- **قوائم الأصدقاء:** صدّر قائمتك JSON وشاركها، واستورد قائمة صديق لمقارنة المشترك والمختلف وإضافة ما يعجبك منها — بدون أي خادم.
- **تحديث بالخلفية:** مهمة BGAppRefreshTask تزامن Stremio وتحدّث مواعيد الحلقات والتنبيهات بدون فتح التطبيق (iOS يقرر التوقيت فعليًا)، مع تذكير بتجديد توقيع SideStore في اليوم السادس قبل انتهاء حد 7 أيام للحساب المجاني.
- **شبكة حلقات:** في صفحة الأنمي، اضغط أي حلقة لتعليمها مشاهدة أو إلغائها وحدها. التقدم لكل حلقة بدقة (مشاهدة ١ و٢ و٥ تعني الحلقة الجاية ٣)، والحالة اليدوية (متوقف/تركته/…) ما تكتب فوقها المزامنة، وتنزيل التقدم يدويًا يثبت: المزامنة تضيف الحلقات الجديدة فقط فوق تصحيحك.
- **أفلام الأنمي وعناصر لم تُطابق:** أفلام الأنمي من Stremio تُستورد كعنصر بحلقة واحدة، وأي عنصر ما قدرنا نطابقه يظهر في الإعدادات مع السبب وزر إضافة يدوية/تجاهل بدل ما يختفي بصمت.
- **حماية البيانات:** نسخ احتياطية دوّارة (آخر ٣) قبل كل حفظ، وكتابة ذرية، وحجر أي ملف تالف باسم مؤرخ مع استرجاع أحدث نسخة سليمة ورسالة توضح وش صار. قائمة فارغة ما تكتب فوق بيانات موجودة أبدًا.
- **مزامنة أسرع:** كاش Cinemeta/TMDB (ذاكرة + قرص مع انتهاء صلاحية)، تخطي عناصر Stremio غير المتغيرة ببصمة، وطلبات متوازية بحد ٥، وتقرير يوضح كم حُدّث وكم تُخطّي.
- **مواسم AniList/MyAnimeList:** التقدم المطلق يتوزع على مواسم/كورات كل خدمة عبر سلسلة التكملات، مقيدًا بعدد حلقات كل موسم، مع سحب الحالة الحالية قبل الرفع فلا ينزّل تقدم أعلى موجود هناك، وتخطي العناصر غير المتغيرة، وتحويل التقييم لتنسيق حسابك في AniList (١٠٠/١٠/٥ نجوم/٣ وجوه). الغموض يُبلَّغ ولا يُخمَّن.
- **إحصائيات صادقة:** الحلقات المستوردة تاريخيًا ما تنفخ أسبوعك الحالي ولا سلسلتك، والساعات تنحسب من مدة الحلقة المعروفة فقط (بدون افتراض ٢٤ دقيقة) مع عرض عدد الحلقات بلا مدة.
- **تشغيل في Stremio (2.5):** زر «شغّل في Stremio» على بطاقات الحلقة القادمة وأكمل المشاهدة وصفحة الأنمي يفتح الحلقة التالية غير المشاهدة مباشرة برابط Stremio العميق الرسمي `stremio:///detail/{type}/{id}/{videoId}` (موثق في Stremio addon SDK)، مع بحث بالعنوان عند غياب المعرّف وبديل ويب عند عدم تثبيت التطبيق.
- **استيراد AniList/MyAnimeList (2.5):** من الإعدادات بعد الربط، اسحب قائمتك كاملة وادمجها: مواسم كل خدمة تُجمّع في عنصر واحد بتقدم مطلق، الجديد يُضاف والموجود يُحدّث بالأعلى تقدمًا فقط، بدون مسح أو تنزيل وبدون مساس بالحالة اليدوية أو الإخفاء، مع تقرير جديد/محدّث/متخطى.
- **مقترح لك (2.5):** قسم في الرئيسية يقترح أنميات من توصيات TMDB لأعلى أعمالك تقييمًا (أو توصيات AniList عند غياب مفتاح TMDB)، مع سبب واضح لكل اقتراح وزر «أضف للمخطط» و«مو مهتم» المحفوظ، وكاش ٢٤ ساعة، واستبعاد ما في قائمتك والمخفي والمتروك.
- **إصلاح تتبع وسجل تشخيص (2.6):** حلقة مشاهدة في Stremio (علامة عين) ما عادت تضيع إذا كان العنصر مضافًا يدويًا أو من «عناصر لم تُطابق» أو مخفيًا ثم أُلغي إخفاؤه: أول مزامنة بلا خط أساس تطبّق المشاهد فعليًا بدل تبنّي خط الأساس بصمت، وبصمة التخطي ما تتخطى عنصرًا فيه حلقات ضمن خط الأساس غير محسوبة محليًا، والحلقات اللي تزيلها يدويًا ما ترجع بالمزامنة أبدًا. في الإعدادات «سجل تشخيص المزامنة» يشرح وش صار مع كل عنصر وليش وقابل للنسخ، وزر «إعادة فحص كاملة» يعيد تقييم كل عناصر Stremio ويحسب أي حلقة مشاهدة ضاعت سابقًا.
- **تحديث كبير (2.7):** لون تطبيق قابل للتخصيص من لوحة ألوان أو منتقي لون مخصص مع معاينة فورية (يُطبق على التبويبات والأزرار والشارات وشريط التقدم وشبكة الحلقات)، مفضلة بارزة بقلب في البطاقات وصفحة الأنمي وقسم «مفضلاتي» بالرئيسية، رئيسية متنوعة بأقسام أكمل المشاهدة/تم تتبعها مؤخرًا/الحلقة القادمة/مفضلاتي/ملخص الشهر/مقترح لك/رائج هالموسم من TMDB/أكملتها مؤخرًا/لسى ما بديتها مع إخفاء وإظهار كل قسم من الإعدادات، ملخص شهري «وش تابعت هذا الشهر» بتنقل بين الشهور وبطاقة قابلة للمشاركة كصورة أو نص، قسم «وين تشاهده» بمنصات TMDB لمنطقتك (السعودية افتراضيًا) مع Stremio كخيارك الحالي، قسم «القصة» قابل للتوسيع يجلب النبذة عند غيابها من TMDB ثم Cinemeta ثم AniList دون مساس بتصحيح مطابقة يدوي، وحلقات مقسمة على مواسمها الفعلية قابلة للطي مع نسبة إكمال كل موسم وزر تعليم الموسم كاملًا والحلقات الخاصة (الموسم ٠) منفصلة عن الترقيم الأساسي.
- **خيارات:** مظهر داكن/فاتح/حسب النظام، اتجاه واجهة عربي أو يسار-ليمين، مدة تذكير «نسيت أنمي؟» (٧/١٤/٣٠ يومًا أو إيقاف)، تنبيه حلقة مساء يوم العرض بنص «نزلت غالبًا» (من TMDB أو Cinemeta بدون مفتاح)، وتصدير أصدقاء آمن افتراضيًا بدون ملاحظات/تقييمات، وقائمة صديق محفوظة محليًا. مفتاح TMDB يقبل v3 القصير أو Read Access Token الطويل (Bearer).

## الخصوصية

- مفاتيحك (مفتاح TMDB وبيانات جلسة Stremio) تُحفظ في **Keychain** على جهازك، ولا تُرفع إلى أي مكان.
- قائمتك محفوظة **على الجهاز**؛ لا يوجد خادم للمطوّر ولا تتبّع ولا إعلانات.
- الاتصالات الخارجية الوحيدة هي إلى TMDB وStremio مباشرة من جهازك، وبمفاتيحك أنت.
- لا تضع مفتاح TMDB أو كلمة مرور Stremio في أي ملف داخل المستودع (repo) — مكانها الوحيد هو شاشة الإعدادات داخل التطبيق.

## البناء

### الخيار 1: GitHub Actions (بدون Mac) — الموصى به

المستودع يحتوي workflow جاهزًا: [`.github/workflows/build-ipa.yml`](.github/workflows/build-ipa.yml) باسم **Build Unsigned IPA**. يبني التطبيق على `macos-latest` بدون توقيع (unsigned) ويغلّفه في ملف IPA.

1. ارفع هذا المشروع إلى مستودع GitHub خاص أو عام (الملفات المطلوبة: `AnimeTracker/`, `AnimeTracker.xcodeproj/`, `.github/`).
2. افتح تبويب **Actions** في المستودع، واختر **Build Unsigned IPA** من القائمة.
3. اضغط **Run workflow** (أو ادفع أي تعديل على ملفات التطبيق — الـ workflow يعمل أيضًا تلقائيًا عند الـ push).
4. انتظر انتهاء التشغيل (علامة ✓ خضراء)، ثم افتح صفحة التشغيل ونزّل الـ artifact المسمى **AnimeTracker-unsigned** من قسم **Artifacts** أسفل الصفحة.
5. فك ضغط الـ artifact لتحصل على `AnimeTracker-unsigned.ipa`، ثم ثبّته على جهازك بإحدى طرق الـ sideloading أدناه.

> ملاحظة: الـ IPA الناتج **غير موقّع** عمدًا (`CODE_SIGNING_ALLOWED=NO`)، لذلك لا يمكن تثبيته مباشرة من الملفات — يحتاج توقيعًا بحساب Apple ID الخاص بك عبر AltStore أو SideStore كما يلي.

### الخيار 2: Xcode على Mac

1. افتح `AnimeTracker.xcodeproj` في Xcode 15 أو أحدث.
2. اختر scheme **AnimeTracker** وجهازك (أو محاكيًا بنظام iOS 16+).
3. للتثبيت على جهازك الحقيقي: من **Signing & Capabilities** اختر فريقك الشخصي (Personal Team) بحساب Apple ID المجاني — قد تحتاج تغيير Bundle Identifier إذا تعارض — ثم اضغط **Run** (⌘R).
4. لإنتاج IPA غير موقّع مثل الـ workflow: من الطرفية داخل مجلد المشروع:

   ```sh
   xcodebuild -project AnimeTracker.xcodeproj -scheme AnimeTracker \
     -configuration Release -sdk iphoneos -derivedDataPath build \
     CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
   mkdir -p Payload
   cp -R build/Build/Products/Release-iphoneos/AnimeTracker.app Payload/
   zip -r AnimeTracker-unsigned.ipa Payload
   ```

لا يحتاج المشروع XcodeGen أو CocoaPods أو Swift Package Manager — مشروع Xcode عادي بلا تبعيات خارجية.

## تثبيت الـ IPA على جهازك (Sideloading)

### قبل البدء: وضع المطوّر (Developer Mode)

على iOS 16 أو أحدث، التطبيقات المثبّتة بهذه الطريقة تتطلب تفعيل وضع المطوّر مرة واحدة:

1. افتح **الإعدادات > الخصوصية والأمان**، وانزل إلى **وضع المطوّر (Developer Mode)** وفعّله.
2. أعد تشغيل الجهاز عندما يطلب ذلك، وبعد الإقلاع أكّد التفعيل وأدخل رمز القفل.
3. إذا لم يظهر خيار «وضع المطوّر»، وصّل الجهاز بكمبيوتر مرة واحدة أو ثبّت تطبيقًا عبر AltStore/SideStore أولًا ثم عد إلى الإعدادات.

### AltStore

1. ثبّت **AltServer** على كمبيوترك (Mac أو Windows) من [altstore.io](https://altstore.io)، وثبّت **AltStore** على جهاز iOS باتباع تعليمات الموقع (يتطلب تسجيل الدخول بـ Apple ID الخاص بك داخل AltServer/AltStore).
2. انقل `AnimeTracker-unsigned.ipa` إلى جهازك (AirDrop أو iCloud Drive أو تطبيق الملفات).
3. افتح AltStore، واذهب إلى تبويب **My Apps**، واضغط **+** أعلى الشاشة، واختر ملف الـ IPA.
4. انتظر اكتمال التثبيت، ثم افتح «متابعة أنمي» من الشاشة الرئيسية. إذا ظهر تنبيه «مطوّر غير موثوق»، اذهب إلى **الإعدادات > عام > VPN وإدارة الجهاز** ووثّق حسابك.

### SideStore

1. ثبّت **SideStore** على جهازك باتباع دليل [sidestore.io](https://sidestore.io) (يتطلب مرة واحدة كمبيوترًا لإعداد ملف الاقتران pairing file، وبعدها يعمل من الجهاز نفسه عبر VPN محلي).
2. انقل `AnimeTracker-unsigned.ipa` إلى جهازك.
3. افتح SideStore، واضغط **+** في تبويب **My Apps**، واختر ملف الـ IPA وسجّل الدخول بـ Apple ID الخاص بك عند الطلب.
4. بعد التثبيت افتح التطبيق، ووثّق المطوّر من **الإعدادات > عام > VPN وإدارة الجهاز** إذا طُلب ذلك.

### حدود حساب Apple ID المجاني — مهم

- التطبيق الموقّع بحساب مجاني **تنتهي صلاحيته بعد 7 أيام**؛ بعدها لن يفتح حتى تعيد توقيعه/تحديثه (refresh) من AltStore أو SideStore. التحديث لا يحذف بياناتك ولا قائمتك.
- بحد أقصى **3 تطبيقات** مثبّتة بهذه الطريقة في الوقت نفسه على الجهاز (بما فيها AltStore/SideStore نفسه عادةً).
- اجعل AltStore/SideStore يحدّث تلقائيًا قبل انتهاء الأسبوع (AltStore يحتاج أن يكون الكمبيوتر على الشبكة نفسها، وSideStore يحدّث من الجهاز نفسه)، أو حدّث يدويًا كل بضعة أيام.
- حساب Apple Developer المدفوع يلغي حدّ الـ 7 أيام، لكنه ليس مطلوبًا لاستخدام هذا التطبيق.

## الإعداد داخل التطبيق

### مفتاح TMDB API

قسم «اكتشاف» يحتاج مفتاحك الخاص (مجاني):

1. أنشئ حسابًا على [themoviedb.org](https://www.themoviedb.org) إن لم يكن لديك حساب.
2. اذهب إلى **Settings > API** (الإعدادات > API) واطلب مفتاحًا (اختر الاستخدام الشخصي/المطوّر كما يناسبك).
3. انسخ **API Key (v3 auth)** — المفتاح القصير، وليس رمز Read Access Token الطويل (v4).
4. في التطبيق: افتح **الإعدادات**، والصق المفتاح في حقل مفتاح TMDB، واحفظ. يُحفظ المفتاح في Keychain على جهازك فقط.

بدون المفتاح تعمل قائمتك المحلية وربط Stremio، ويبقى «اكتشاف» متوقفًا حتى تدخل المفتاح.

### ربط Stremio

1. في التطبيق افتح **الإعدادات > Stremio** واختر ربط الحساب.
2. سجّل الدخول ببيانات حساب Stremio الخاص بك داخل التطبيق (تُستخدم الجلسة للمزامنة وتُحفظ في Keychain).
3. بعد الربط تتم المزامنة تلقائيًا: مكتبة Stremio تنعكس في قائمتك، وتعديلاتك تُزامَن راجعة إلى حسابك. يمكنك قطع الربط في أي وقت من الإعدادات نفسها دون حذف قائمتك المحلية.

## حل المشكلات

- **«مفتاح TMDB غير صالح» أو قسم اكتشاف فارغ:** تأكد أنك نسخت مفتاح **v3** من **Settings > API** في themoviedb.org (وليس رمز v4 الطويل)، وبدون مسافات زائدة في البداية أو النهاية. أعد لصقه في إعدادات التطبيق واحفظ، ثم تحقق من اتصال الإنترنت. المفاتيح الجديدة قد تحتاج دقائق حتى تُفعَّل لدى TMDB.
- **انقطع ربط Stremio أو توقفت المزامنة:** افتح **الإعدادات > Stremio** واقطع الربط ثم أعد ربط الحساب وتسجيل الدخول (قد تنتهي الجلسة أو تتغير كلمة المرور). قائمتك المحلية لا تُحذف عند قطع الربط.
- **التطبيق لا يفتح بعد أسبوع («غير متاح» أو يغلق فورًا):** انتهت صلاحية التوقيع المجاني (7 أيام). افتح AltStore أو SideStore واضغط **Refresh** بجانب التطبيق (مع تشغيل AltServer على الشبكة نفسها إن كنت تستخدم AltStore)، ثم افتح التطبيق — بياناتك كما هي.
- **لا يظهر «وضع المطوّر» في الإعدادات:** حدّث iOS إلى 16 أو أحدث، ووصّل الجهاز بكمبيوتر أو ثبّت AltStore/SideStore أولًا، ثم ابحث في **الإعدادات > الخصوصية والأمان**.
- **فشل الـ workflow في GitHub Actions:** افتح سجل الخطوة الفاشلة؛ غالبًا السبب ملف Swift ناقص أو خطأ تجميع. تأكد أن كل ملفات `AnimeTracker/*.swift` مرفوعة، وأن اسم الـ scheme هو `AnimeTracker`.
- **رسالة «مطوّر غير موثوق» عند أول فتح:** **الإعدادات > عام > VPN وإدارة الجهاز** > حسابك > **توثيق**.

## بنية المشروع

```
AnimeTracker.xcodeproj/        مشروع Xcode (هدف واحد، iOS 16.0، SwiftUI)
AnimeTracker/
  AnimeTrackerApp.swift        نقطة دخول التطبيق
  Models.swift                 نماذج البيانات
  Keychain.swift               حفظ المفاتيح في Keychain
  Store.swift                  مخزن القائمة المحلية والحالة
  TMDBService.swift            عميل TMDB API
  StremioService.swift         عميل Stremio والمزامنة
  ContentView.swift            التبويبات: الرئيسية/قائمتي/الجدول/إحصائيات/الإعدادات
  HomeView.swift               الرئيسية: مزامنة، تتبع مؤخرًا، حلقة قادمة، نسيت أنمي
  ScheduleView.swift           جدول حلقات الأسبوع لقائمتك
  MyListView.swift             قائمتي
  DiscoverView.swift           بحث/إضافة من داخل قائمتي (TMDB)
  EntryDetailView.swift        تفاصيل العمل
  ExternalSyncService.swift    مزامنة AniList وMyAnimeList
  OAuthService.swift           تسجيل دخول OAuth داخل التطبيق (MAL + AniList)
  NotificationService.swift    التنبيهات المحلية
  StatsView.swift              الإحصائيات والإنجازات
  FriendsView.swift            تصدير/استيراد ومقارنة قوائم الأصدقاء
  MatchCorrectionView.swift    تصحيح مطابقة TMDB
  SettingsView.swift           الإعدادات (TMDB + Stremio + AniList + MAL + التنبيهات)
  MetadataCache.swift          كاش Cinemeta/TMDB (ذاكرة + قرص)
  BackgroundRefreshService.swift  تحديث بالخلفية BGAppRefreshTask
Tests/AnimeTrackerTests/       اختبارات منطق (XCTest، غير مربوطة بهدف بعد)
AnimeTrackerWidget/            ويدجت الحلقة القادمة (ملفات جاهزة، غير مربوطة بالبناء بعد — انظر README-WIDGET.md)
  Assets.xcassets/             أيقونة التطبيق ولون التمييز
.github/workflows/build-ipa.yml  بناء IPA غير موقّع عبر GitHub Actions
```

- Bundle Identifier: `com.ghazoul.animetracker` — اسم العرض: Anitr (الإصدار 2.6، بناء 10).
- لا تبعيات خارجية، ولا مفاتيح أو أسرار داخل المستودع.

## الاختبارات

`Tests/AnimeTrackerTests/ProgressLogicTests.swift` فيه اختبارات XCTest لمنطق تحليل `video_id` (IMDb/Kitsu/MAL/AniList)، فك bitfield والـ anchor، التقدم لكل حلقة، الحالة اليدوية، تثبيت تنزيل التقدم، وتحويل تقييم AniList. **بصراحة: ما فيه هدف اختبارات مربوط في المشروع بعد** لأن ملف المشروع يدوي وما عندنا Xcode محلي للتحقق من إضافة هدف جديد بأمان. للتشغيل: في Xcode اختر File > New > Target > Unit Testing Bundle باسم `AnimeTrackerTests`، أضف ملفات مجلد `Tests/AnimeTrackerTests` له، ثم Cmd+U.

## تثبيت بيئة البناء (مطلوب من صاحب المستودع)

الـ workflow الحالي يستخدم `macos-latest`، وهذا يتحرك مع الوقت وممكن يكسر البناء فجأة عند تحديث Xcode. التثبيت الأفضل: `runs-on: macos-14` (أو أحدث نسخة ثابتة متاحة) مع اختيار Xcode صريح عبر `sudo xcode-select -s /Applications/Xcode_15.4.app` أو أكشن `maxim-lobanov/setup-xcode`. تعديل `.github/workflows/build-ipa.yml` يحتاج صلاحية workflow على GitHub، فهذه خطوة على صاحب المستودع أو تحديث لاحق بصلاحية كاملة — ما نُفذت في 2.3.

---

# AnimeTracker (English summary)

A standalone native iOS anime tracker built with SwiftUI (iOS 16.0+, iPhone & iPad, no external dependencies). It keeps a **local on-device list**, offers **TMDB discovery using your own API key** entered in Settings, and **links your Stremio account with automatic library sync**. Keys/session data live in the **Keychain**; your list never leaves the device except to TMDB/Stremio directly.

**Build without a Mac:** push this repo to GitHub, open **Actions → Build Unsigned IPA → Run workflow**, then download the **AnimeTracker-unsigned** artifact and unzip it to get `AnimeTracker-unsigned.ipa`. The workflow builds with `CODE_SIGNING_ALLOWED=NO` on `macos-latest`. **With a Mac:** open `AnimeTracker.xcodeproj` in Xcode 15+ (Swift 5.9+ toolchain; `SWIFT_VERSION` is the 5.0 language mode Xcode expects) and run, or use the `xcodebuild` command in the Arabic section above to produce the same unsigned IPA.

**Sideload:** enable **Developer Mode** (Settings → Privacy & Security → Developer Mode, restart), then install the IPA with **AltStore** (AltServer on your computer, My Apps → + → pick the IPA) or **SideStore** (My Apps → + → pick the IPA), trusting your Apple ID under Settings → General → VPN & Device Management if prompted. A free Apple ID signs for **7 days** with at most **3 sideloaded apps** — refresh from AltStore/SideStore before expiry; your data is preserved.

**Setup:** get a free TMDB **v3 API key** at themoviedb.org → Settings → API and paste it into the app's Settings; link Stremio from Settings inside the app for automatic sync. Troubleshooting: invalid TMDB key → re-copy the v3 key without spaces; Stremio sync stops → disconnect and reconnect in Settings; app won't open after a week → refresh it in AltStore/SideStore.

- **معلومات العمل (2.8):** قسم في صفحة الأنمي يعرض تاريخ النزول وحالة العمل والمواسم والحلقات والاستوديو والمنتجين (بشعارات TMDB إن توفرت) والمخرج/المؤلف الأصلي والشخصيات الرئيسية بصورها ومؤدي الأصوات اليابانيين في صف أفقي مع عرض الكل. البيانات من AniList العام (بدون توكن) وTMDB بمفتاح المستخدم، مع كاش ٧ أيام، ودون مساس بتصحيح مطابقة يدوي. زر «شغّل في Stremio» يفتح العمل/الحلقة مباشرة بأي معرّف متوفر (IMDb يُثرى من TMDB عند الحاجة، أو anilist:/mal:) ولا يلجأ للبحث إلا عند غياب كل المعرفات مع تنبيه يوضح السبب. أسماء الأنمي إنجليزية افتراضيًا بدل اليابانية، مع خيار لغة العنوان في الإعدادات (إنجليزي/عربي إن توفر/أصلي) وبحث يشمل كل الصيغ.
