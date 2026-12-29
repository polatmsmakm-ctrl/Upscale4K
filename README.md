# وضوح

تطبيق آيفون وآيباد يكبّر الصور إلى 4K (الضلع الأطول 3840 بكسل) بالذكاء الاصطناعي على الجهاز نفسه، بدون إنترنت.

- **سريع:** `realesr-general-x4v3`
- **أدق:** `RealESRGAN_x4plus`

كل رفعة على `main` تبني ملف IPA غير موقّع في تبويب Actions.

لإعادة تحويل النماذج: `python tools/convert_models.py <مجلد الأوزان> Wudooh/Models` (torch 2.7 و coremltools 9).

النماذج من [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN) برخصة BSD-3-Clause، ونصها في `THIRD_PARTY_LICENSE`.
الصورة التجريبية Chelsea من scikit-image برخصة CC0.
