import SwiftUI

/// Sign in with Google block shared by Profile and Settings
/// (Nexep 3.2): the practical sign-in, since Apple's
/// entitlement may not survive free SideStore signing. The
/// Client ID itself is entered once in Settings > advanced.
struct GoogleSignInSection: View {
    @EnvironmentObject private var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.googleSignedIn {
                HStack(spacing: 12) {
                    ProfileAvatarView(size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.googleDisplayName ?? store.profileDisplayName)
                            .font(.headline)
                            .lineLimit(1)
                        if let email = store.googleEmail {
                            Text(email)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        Text("مسجّل بـ Google (هوية محلية)")
                            .font(.caption.bold())
                            .foregroundColor(.green)
                    }
                    Spacer()
                }
                Button(role: .destructive) {
                    store.signOutGoogle()
                } label: {
                    Label("تسجيل الخروج من Google",
                          systemImage: "rectangle.portrait.and.arrow.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    Task { await store.signInWithGoogle() }
                } label: {
                    HStack(spacing: 10) {
                        if store.googleSigningIn {
                            ProgressView()
                        } else {
                            Text("G")
                                .font(.title3.bold())
                                .foregroundColor(
                                    Color(red: 0.26, green: 0.52, blue: 0.96))
                        }
                        Text("تسجيل الدخول بـ Google")
                            .font(.headline)
                            .foregroundColor(.black)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Color.white,
                                in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.secondary.opacity(0.35),
                                    lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(store.googleSigningIn)

                if !store.hasGoogleClientId {
                    Text("لسى ما حطيت Google Client ID. أنشئه مرة وحدة (الخطوات تحت) والصقه في الإعدادات ← متقدم ← Google، وبعدها اضغط الزر فوق. ما فيه أي مفتاح مدمج في التطبيق.")
                        .font(.caption.bold())
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text("تسجيل Google هنا هوية محلية على جهازك فقط: يجيب اسمك وبريدك وصورتك من حسابك لعرضها في ملفك، بدون أي صلاحية على Gmail أو Drive، وبدون خادم Nexep أو مزامنة سحابية. قائمتك ومفضلتك تبقى على جهازك سواء سجّلت أو لا، والتوكنات في Keychain وتتجدد تلقائيًا.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            DisclosureGroup("كيف أنشئ Google Client ID؟") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("١. من console.cloud.google.com أنشئ مشروعًا جديدًا (أو اختر مشروعك)، ثم افتح Google Auth Platform وأكمل شاشة الموافقة: اسم التطبيق Nexep، والجمهور External، وأضف بريدك كمستخدم تجريبي (Test user) إذا بقي التطبيق بوضع Testing.")
                    Text("٢. من APIs & Services ← Credentials اضغط Create credentials ← OAuth client ID.")
                    Text("٣. نوع التطبيق: iOS. الاسم: Nexep. ومعرّف الحزمة (Bundle ID) بالضبط: com.ghazoul.animetracker")
                    Text("٤. انسخ Client ID (ينتهي بـ .apps.googleusercontent.com) والصقه في الإعدادات ← متقدم ← Google. ما فيه Client Secret لعميل iOS، فلا تشارك أي سر مع أحد.")
                    Text("٥. ارجع هنا واضغط «تسجيل الدخول بـ Google» ووافق في صفحة Google الرسمية. التطبيق ما يشوف كلمة مرورك أبدًا.")
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(.semibold))

            if let message = store.googleMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
