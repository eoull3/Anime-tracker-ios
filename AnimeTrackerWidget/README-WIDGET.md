# ويدجت Nexep — «الحلقة القادمة» (WidgetKit)

ويدجت صغير/متوسط يعرض أقرب حلقة قادمة: العنوان، رقم الحلقة، وعدّاد
«نزلت الآن / تنزل اليوم / بعد X أيام». يقرأ البيانات من App Group
UserDefaults، ويعيد تحميل الـ timeline يوميًا (منتصف الليل) أو عند
تاريخ نزول الحلقة أيهما أقرب.

> **الحالة الحالية (2.9): الملفات محدثة لكنها غير مربوطة في المشروع عمدًا.**
> لا يوجد Target للويدجت في `project.pbxproj`. التطبيق الرئيسي **يكتب**
> البيانات فعليًا منذ 2.4 (`Store.updateWidgetSummary`: الحلقة القادمة،
> ومنذ 2.9 أيضًا «أكمل المشاهدة» والسلسلة)، والويدجت يدعم الرئيسية
> (صغير/متوسط) وشاشة القفل (accessoryRectangular/Circular/Inline)،
> لكن ربط الـ target ما زال مؤجلًا لمخاطر التوقيع الجانبي أدناه،
> فلا يُدّعى أن الويدجت يعمل على الجهاز بعد. Live Activity مؤجلة
> للسبب نفسه (تحتاج نفس الـ extension) وبديلها المنفذ إشعار غني
> بزر «شغّل في Stremio». اقرأ «لماذا لم يُربط افتراضيًا» قبل أي ربط.

## الملفات

| الملف | الغرض |
|---|---|
| `AnimeTrackerWidget.swift` | الـ Widget + TimelineProvider + العرض (صغير/متوسط + حالة فارغة) |
| `Info.plist` | تعريف الـ extension (`com.apple.widgetkit-extension`) |
| `AnimeTrackerWidget.entitlements` | App Group: `group.com.ghazoul.animetracker` |

## عقد البيانات (Data Contract)

- **Suite:** `group.com.ghazoul.animetracker`
- **المفتاح:** `widgetNextEpisodeJSON`
- **القيمة:** JSON (Data أو String — القارئ يقبل الحالتين):

```json
{
  "title": "Frieren",
  "episode": 13,
  "airDate": "2026-12-20T15:00:00Z",
  "posterPath": "/abc123.jpg"
}
```

- `title`: String — عنوان الأنمي.
- `episode`: Int — رقم الحلقة (يقبل القارئ نصًا رقميًا أيضًا).
- `airDate`: String بصيغة ISO8601 (مع/بدون أجزاء ثانية أو منطقة زمنية،
  أو تاريخ فقط `yyyy-MM-dd`).
- `posterPath`: اختياري — رابط كامل، أو مسار TMDB يبدأ بـ `/`
  فيُكمل إلى `https://image.tmdb.org/t/p/w342/...`.
  يُجلب الملصق داخل الـ TimelineProvider (لا AsyncImage في العرض).
- إن غابت البيانات أو فسد الـ JSON يعرض الويدجت الحالة الفارغة
  «لا حلقة قادمة — افتح Nexep لتحديث قائمتك» بدل أن ينهار.

## ما ينقص من جهة التطبيق الرئيسي (لم يُنفذ بعد)

الويدجت وحده لا يكفي؛ التطبيق الرئيسي يجب أن:

1. يحمل **نفس App Group entitlement** (ملف `AnimeTracker.entitlements`
   جديد + `CODE_SIGN_ENTITLEMENTS` على Target التطبيق) — بدونه لا يرى
   الطرفان نفس الـ suite.
2. يكتب الـ JSON كلما تغيّرت الحلقة القادمة، ثم يطلب تحديث الويدجت:

```swift
import WidgetKit

func publishNextEpisode(title: String, episode: Int, airDate: Date, posterPath: String?) {
    let payload: [String: Any] = [
        "title": title,
        "episode": episode,
        "airDate": ISO8601DateFormatter().string(from: airDate),
        "posterPath": posterPath as Any,
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: payload),
          let defaults = UserDefaults(suiteName: "group.com.ghazoul.animetracker")
    else { return }
    defaults.set(data, forKey: "widgetNextEpisodeJSON")
    WidgetCenter.shared.reloadTimelines(ofKind: "AnimeTrackerNextEpisodeWidget")
}
```

(عند غياب حلقة قادمة: احذف المفتاح بـ `removeObject(forKey:)` ثم أعد التحميل.)

حاليًا **لا شيء في التطبيق يكتب هذا المفتاح** — لو رُبط الويدجت اليوم
لعرض الحالة الفارغة دائمًا.

## لماذا لم يُربط افتراضيًا؟ تقييم المخاطر بصدق

### 1. خطر كسر البناء كله (عالٍ)

`project.pbxproj` في هذا المشروع مكتوب/معدّل يدويًا، والبناء يتم في
GitHub Actions وينتج IPA غير موقّع. إضافة Widget Extension يدويًا في
الـ pbxproj تتطلب دفعة واحدة: `PBXNativeTarget` جديد، Build Phases
(Sources/Frameworks/Resources)، مرحلة **Embed App Extensions** في
التطبيق الرئيسي، Target Dependency، مرجع منتج `.appex`، إعدادات بناء
كاملة (Debug/Release) بـ Bundle ID وEntitlements وInfo.plist، ومراجع
ملفات — كلها بـ UUIDs مترابطة. خطأ واحد في مرجع واحد قد يجعل
`xcodebuild` يفشل للمشروع بأكمله، فيتوقف إصدار التطبيق نفسه (لا
الويدجت فقط)، ولا توجد بيئة Xcode محلية هنا للتجربة قبل الدفع —
الاكتشاف يكون بعد فشل CI. المقابل الحالي صفر: لا كاتب بيانات بعد،
فالويدجت المربوط اليوم يعرض حالة فارغة فقط.

### 2. خطر التوقيع الجانبي وApp Groups (عالٍ، وقد يكون مانعًا)

التثبيت عند المستخدم عبر SideStore/AltStore بحساب Apple مجاني
(Personal Team). مشاكل متوقعة، بدرجات يقين مختلفة:

- **App Groups قدرة (Capability) تحتاج Provisioning Profile يصرّح
  بها.** الحسابات المجانية مقيدة القدرات، وApp Groups من القدرات
  غير المتاحة عادة في الـ free provisioning. عند إعادة التوقيع
  جانبيًا، الـ entitlement غير المصرّح به إما يُحذف بصمت (فيعمل
  الويدجت لكن لا يصل للـ suite المشتركة = حالة فارغة دائمًا) أو
  يرفض النظام التثبيت لعدم تطابق الـ entitlements مع الـ profile.
  أي النتيجتين تحدث يعتمد على أداة التوقيع وإصدار iOS — لا يمكن
  الجزم دون تجربة على الجهاز نفسه.
- **إعادة كتابة المعرفات:** أدوات التوقيع الجانبي تعيد كتابة Bundle
  IDs (وأحيانًا App Group IDs) لتفادي التصادم. إن أُعيدت كتابة
  مجموعة التطبيق والويدجت بصورتين مختلفتين، أو بقي الكود يطلب
  `group.com.ghazoul.animetracker` حرفيًا بينما الـ entitlement
  الفعلي مختلف، تنقطع المشاركة بصمت أيضًا.
- **حد التطبيقات المجاني:** الحساب المجاني يسمح بعدد محدود جدًا من
  التطبيقات المثبتة جانبيًا في وقت واحد (3 تطبيقات)، والـ app
  extension يُحسب عادة كتطبيق/App ID مستقل — أي أن Nexep + الويدجت
  قد يستهلكان خانتين من ثلاث، ويستهلكان App IDs إضافية من حصة
  إنشاء الـ App IDs الأسبوعية، مع انتهاء التوقيع كل 7 أيام للطرفين.
- **حساب مطور مدفوع (99$/سنة)** يحل مشكلة الـ provisioning وApp
  Groups جذريًا، لكنه لا يلغي إعادة كتابة المعرفات في مسار
  SideStore المجاني إن بقي التثبيت عبره.

الخلاصة: حتى لو نجح الربط والبناء، احتمال أن يعمل الويدجت فعليًا
(بيانات حقيقية لا حالة فارغة) على التثبيت الجانبي الحالي غير مضمون،
بينما احتمال كسر إصدار التطبيق العامل قائم. لذلك تُركت الملفات
جاهزة ومعزولة: مجلد غير مرجعي في الـ pbxproj لا يؤثر على البناء
الحالي إطلاقًا، والربط خطوة مقصودة لاحقة بعد تجربة على جهاز.

## خطوات الربط الدقيقة في Xcode (عند اتخاذ القرار)

> نفّذها في Xcode نفسه، لا بتحرير الـ pbxproj يدويًا، وعلى فرع/نسخة
> منفصلة أولًا. تحقق من بناء CI وتثبيت SideStore قبل الدمج للإصدار.

1. افتح `AnimeTracker.xcodeproj` في Xcode.
2. **File ← New ← Target… ← Widget Extension**، الاسم
   `AnimeTrackerWidget`، وألغِ تفعيل Live Activity / Control إن ظهرا.
   اختر **Embed in Application: AnimeTracker** إن سأل.
3. احذف ملفات القالب التي أنشأها Xcode داخل مجلد الـ target الجديد
   (الـ `.swift` والـ `Info.plist` الافتراضية)، ثم اسحب ملفات هذا
   المجلد الثلاثة إلى الـ target: `AnimeTrackerWidget.swift` و
   `Info.plist` و`AnimeTrackerWidget.entitlements`
   (فعّل *Copy items if needed* فقط إن لم تكن في مكانها، وتأكد أن
   Target Membership للـ `.swift` هو الويدجت وحده).
4. في إعدادات Target الويدجت (Signing & Capabilities + Build Settings):
   - **Bundle Identifier:** `com.ghazoul.animetracker.widget`
     (يجب أن يبدأ بـ Bundle ID التطبيق `com.ghazoul.animetracker`).
   - **Deployment Target:** iOS 16.0 (مثل التطبيق).
   - **Marketing/Current Project Version:** نفس قيم التطبيق.
   - **Info.plist File:** `AnimeTrackerWidget/Info.plist`، و
     `GENERATE_INFOPLIST_FILE = NO` (الملف هنا كامل).
   - **Code Signing Entitlements:**
     `AnimeTrackerWidget/AnimeTrackerWidget.entitlements`.
   - أضف قدرة **App Groups** وفعّل `group.com.ghazoul.animetracker`.
5. في Target التطبيق الرئيسي **AnimeTracker**:
   - أضف قدرة **App Groups** بنفس المجموعة
     `group.com.ghazoul.animetracker` (سينشئ Xcode ملف
     `AnimeTracker.entitlements` ويضبط `CODE_SIGN_ENTITLEMENTS`).
   - تأكد في **Build Phases** من وجود مرحلة *Embed Foundation
     Extensions* (أو *Embed App Extensions*) تحتوي
     `AnimeTrackerWidget.appex`، ومن وجود الويدجت في *Dependencies*.
6. نفّذ كاتب البيانات في التطبيق الرئيسي (الكود أعلاه) واستدعِه عند
   كل تغيّر للحلقة القادمة وبعد كل مزامنة.
7. ابنِ وشغّل مخطط الويدجت (Scheme الخاص بالويدجت) على جهاز حقيقي،
   أضف الويدجت للشاشة الرئيسية، وتأكد أنه يعرض بيانات حقيقية لا
   الحالة الفارغة.
8. حدّث GitHub Actions إن لزم: البناء غير الموقّع
   (`CODE_SIGNING_ALLOWED=NO`) يجب أن يضمّن `.appex` داخل
   `PlugIns/` في الـ IPA — تحقق بفك الـ IPA وفحص
   `Payload/AnimeTracker.app/PlugIns/AnimeTrackerWidget.appex`
   قبل النشر في مصدر SideStore.
9. جرّب التثبيت الفعلي عبر SideStore بالحساب المجاني قبل إعلان
   الميزة: إن فشل التثبيت، أو ثبت الويدجت وبقي فارغًا رغم كتابة
   التطبيق للبيانات، فالمشكلة غالبًا App Groups/إعادة كتابة
   المعرفات (انظر المخاطر) — عندها التراجع هو حذف Target الويدجت
   ومرحلة الـ Embed فقط، ويعود التطبيق كما كان.

## ملاحظات

- نوع الويدجت (`kind`): `AnimeTrackerNextEpisodeWidget` — يجب أن
  يطابق ما يستخدمه التطبيق في `reloadTimelines(ofKind:)`.
- فتح الويدجت ينقل إلى `anitr://` (نفس مخطط التطبيق الحالي).
- الـ timeline: مدخل الآن + مدخل عند لحظة `airDate` إن كانت مستقبلية
  (ليتحول النص إلى «نزلت الآن» في وقته)، وسياسة إعادة تحميل عند
  منتصف الليل القادم أو بعد دقيقة من `airDate` أيهما أقرب.
