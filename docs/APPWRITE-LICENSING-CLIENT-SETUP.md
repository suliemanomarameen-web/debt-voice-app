# ربط حسابات تطبيق دفتر الديون مع Appwrite

هذه الإعدادات تخص مشروع الاختبار الحالي فقط. لا تنقلها إلى نسخة إنتاج قبل إنشاء مشروع إنتاج منفصل ومراجعة إعداداته.

## إعدادات عامة

- Appwrite endpoint: `https://sgp.cloud.appwrite.io/v1`
- Project ID: `6b00ac380004a95f4abb`
- Admin Function ID: `6b049bb3001f08e00753`
- Android application ID: `ye.sulieman.debtbook`
- Flutter SDK: `3.29.0`
- Appwrite Flutter SDK: `27.0.0` (مناسب لبيئة Dart 3.7 ويطابق خط SDK الحديث للخادم).

معرّف المشروع والدالة عامّان. **لا تضع Appwrite API Key أو أي مفتاح خادم داخل APK.**

## إعداد Appwrite Console المطلوب

1. افتح مشروع `debt-license-test`.
2. من Platforms أضف Android platform بالمعرّف الدقيق `ye.sulieman.debtbook`.
3. من Auth فعّل Email/Password.
4. في إعدادات Function `-debt-license-admin` اجعل Execute permission للمستخدمين المسجلين فقط (`users`) إذا أردت السماح للتطبيق باستدعاء مسار طلب التسجيل. لا تجعل التنفيذ عاماً لمجرد تجاوز مشكلة الصلاحيات؛ المسارات الإدارية تتحقق من super_admin داخل الخادم.
5. لا تفعّل `OFFICE_REGISTRATION_SUBMISSION_ENABLED` قبل تجهيز مخطط الجداول وتشغيل اختبارات Appwrite الحية.

## ما يفعله التطبيق

- ينشئ حساب Appwrite أو يسجل الدخول بالبريد وكلمة المرور.
- يعتمد على CookieJar الدائم الذي يوفره Appwrite Flutter SDK ويحفظ جلسة المستخدم في مساحة التطبيق الخاصة. لا يطلب التطبيق سر الجلسة باستخدام API Key ولا يخزنه بنفسه.
- ينشئ JWT قصير العمر عند إرسال طلب التسجيل؛ لا يحفظ JWT.
- يستدعي Function ID المحدد باستخدام `/health` ثم `/registration-requests`.
- لا يرسل هوية مقدم الطلب أو بريده أو دوره من حقول الواجهة؛ الخادم يستخرجها من Appwrite JWT.
- لا يفعّل أي مكتب أو اشتراك ولا يغير بوابة التطبيق المحلي.

## حدود هذه المرحلة

- المشروع الحالي هو مشروع اختبار `debt-license-test`.
- مسار إرسال طلب التسجيل على الخادم ما زال معطلاً افتراضياً حتى اكتمال schema migration واختبارات المعاملات الحية.
- شاشة الحساب لا تفرض الترخيص على التطبيق ولا تمنع تسجيل الديون؛ هذا مقصود حتى يكتمل entitlement/device API وتُختبر فترة السماح سبعة أيام.
- لم يتم بناء APK أو نشر أي نسخة من هذا الفرع.
