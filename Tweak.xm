// OwnLiveCard —— 卡密门（方案 B）
// 作用：hook 插件总闸 _OLActivateRuntimeOK + 面板打开入口，校验你自己服务器的卡密
// 编译：Theos；无需修改本文件即可出包（kAPI / kPubB64 已在下方填好）

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <substrate.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <unistd.h>

// ======================= 配置区 =======================
// 【必改】你的服务器地址（不带结尾斜杠）
static NSString *const kAPI = @"https://key.tikto.top";

// 公钥（由 gen_keys.py 生成，已内置；换密钥需重新生成）
static NSString *const kPubB64 =
    @"MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEGJONsN0AwJ5QeJOqFL8Saf/c0mTUg5Yit30ya1attYdIyzFTJFTbAoTVyvjxwk2kZPTLCxlHx3tXnJzzdsVEZQ==";

static NSString *const kKeyLicense = @"owcard.license";
static NSString *const kKeySig     = @"owcard.sig";
static NSString *const kKeyExp     = @"owcard.exp";
static NSString *const kKeyType    = @"owcard.type";
static NSString *const kKeyLastOK  = @"owcard.lastok";
// =====================================================

static uintptr_t gBase = 0;
static SecKeyRef gPub = NULL;
static BOOL gAsking = NO;
static BOOL gOK = NO;
static NSTimeInterval gNextCheck = 0;

static uintptr_t findBase(const char *needle) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *n = _dyld_get_image_name(i);
        if (n && strstr(n, needle))
            return (uintptr_t)_dyld_get_image_header(i);
    }
    return 0;
}

static NSString *deviceID(void) {
    static NSString *d = nil;
    if (!d) {
        d = [[[UIDevice currentDevice] identifierForVendor] UUIDString];
        if (!d.length) d = @"unknown-device";
    }
    return d;
}

static SecKeyRef pubKey(void) {
    if (gPub) return gPub;
    NSData *der = [[NSData alloc] initWithBase64EncodedString:kPubB64 options:0];
    if (!der) return NULL;
    NSDictionary *attrs = @{
        (id)kSecAttrKeyType:       (id)kSecAttrKeyTypeECSECPrimeRandom,
        (id)kSecAttrKeyClass:      (id)kSecAttrKeyClassPublic,
        (id)kSecAttrKeySizeInBits: @256
    };
    gPub = SecKeyCreateWithData((__bridge CFDataRef)der,
                                (__bridge CFDictionaryRef)attrs, NULL);
    return gPub;
}

// 验签 + 校验设备 + 校验到期；返回剩余天数（-1 表示无效）
static NSInteger parseLicense(NSString *license, NSString *sigB64) {
    if (!license.length || !sigB64.length) return -1;
    NSData *payload = [[NSData alloc] initWithBase64EncodedString:license options:0];
    NSData *sig     = [[NSData alloc] initWithBase64EncodedString:sigB64 options:0];
    if (!payload || !sig) return -1;

    SecKeyRef pk = pubKey();
    if (!pk) return -1;
    BOOL ok = SecKeyVerifySignature(pk,
                kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
                (__bridge CFDataRef)payload, (__bridge CFDataRef)sig, NULL);
    if (!ok) return -1;

    NSDictionary *j = [NSJSONSerialization JSONObjectWithData:payload options:0 error:nil];
    if (!j) return -1;
    if ([j[@"device"] isKindOfClass:[NSString class]] &&
        ![j[@"device"] isEqualToString:deviceID()]) return -1;

    double exp = [j[@"exp"] doubleValue];       // 0 = 永久
    if (exp <= 0) return 9999;
    double left = exp / 1000.0 - [[NSDate date] timeIntervalSince1970];
    if (left <= 0) return 0;
    return (NSInteger)(left / 86400.0) + 1;
}

// 缓存判定：30 秒内不重复读盘
static BOOL licenseOK(void) {
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    if (now < gNextCheck) return gOK;

    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *lic = [d stringForKey:kKeyLicense];
    NSString *sig = [d stringForKey:kKeySig];
    double exp = [d doubleForKey:kKeyExp];
    double lastOK = [d doubleForKey:kKeyLastOK];

    NSInteger left = parseLicense(lic, sig);
    if (left < 0) {
        gOK = NO;
    } else if (left == 0) {
        gOK = NO;                       // 已到期
    } else if (left >= 9999) {
        gOK = YES;                      // 永久
    } else {
        // 离线宽限：体验 2h / 周卡 1d / 月卡 3d，缓存签名有效期内的
        double grace = 86400.0;
        NSString *type = [d stringForKey:kKeyType];
        if ([type isEqualToString:@"day"])       grace = 7200.0;
        else if ([type isEqualToString:@"week"]) grace = 86400.0;
        else                                     grace = 3 * 86400.0;
        BOOL fresh = (lastOK > 0) &&
                     ([[NSDate date] timeIntervalSince1970] - lastOK < grace);
        gOK = fresh;
    }
    gNextCheck = now + 30.0;
    return gOK;
}

static void saveLicense(NSDictionary *resp) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setObject:resp[@"license"] ?: @"" forKey:kKeyLicense];
    [d setObject:resp[@"sig"] ?: @""     forKey:kKeySig];
    [d setDouble:([resp[@"expire"] doubleValue]) forKey:kKeyExp];
    [d setObject:resp[@"type"] ?: @""    forKey:kKeyType];
    [d setDouble:[[NSDate date] timeIntervalSince1970] forKey:kKeyLastOK];
    [d synchronize];
    gNextCheck = 0;
}

static void showAlert(NSString *title, NSString *msg) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *w = UIApplication.sharedApplication.keyWindow;
        UIViewController *vc = w.rootViewController;
        while (vc.presentedViewController) vc = vc.presentedViewController;
        UIAlertController *a = [UIAlertController alertControllerWithTitle:title
                                    message:msg preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [vc presentViewController:a animated:YES completion:nil];
    });
}

static void activate(NSString *code, void (^done)(BOOL)) {
    NSURL *u = [NSURL URLWithString:[kAPI stringByAppendingString:@"/api/activate"]];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u];
    r.HTTPMethod = @"POST";
    r.timeoutInterval = 8;
    [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSDictionary *body = @{@"code": code ?: @"", @"device": deviceID()};
    r.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    [[[NSURLSession sharedSession] dataTaskWithRequest:r
      completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err || !data) { done(NO); return; }
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([j[@"ok"] boolValue]) {
            saveLicense(j);
            done(YES);
        } else {
            done(NO);
        }
      }] resume];
}

static void askCard(void) {
    if (gAsking) return;
    gAsking = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *w = UIApplication.sharedApplication.keyWindow;
        UIViewController *vc = w.rootViewController;
        while (vc.presentedViewController) vc = vc.presentedViewController;

        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"激活"
                                message:@"请输入卡密（体验 / 周卡 / 月卡 / 长期）"
                         preferredStyle:UIAlertControllerStyleAlert];
        [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
            tf.placeholder = @"OL-XXXX-XXXX";
            tf.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
            tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        }];
        [a addAction:[UIAlertAction actionWithTitle:@"激活" style:UIAlertActionStyleDefault
          handler:^(UIAlertAction *act) {
            NSString *code = [a.textFields.firstObject.text
                              stringByTrimmingCharactersInSet:
                              [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!code.length) { gAsking = NO; return; }
            activate(code, ^(BOOL ok) {
                gAsking = NO;
                if (ok) {
                    showAlert(@"激活成功", [NSString stringWithFormat:@"剩余 %ld 天",
                                             (long)parseLicense(
                                                 [[NSUserDefaults standardUserDefaults] stringForKey:kKeyLicense],
                                                 [[NSUserDefaults standardUserDefaults] stringForKey:kKeySig])]);
                } else {
                    showAlert(@"激活失败", @"卡密无效、已过期或已绑定其它设备");
                }
            });
          }]];
        [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel
          handler:^(UIAlertAction *act) { gAsking = NO; }]];
        [vc presentViewController:a animated:YES completion:nil];
    });
}

// ---------------- hook：功能总闸 ----------------
static BOOL (*orig_RuntimeOK)(void);

static BOOL my_RuntimeOK(void) {
    if (licenseOK()) return YES;
    askCard();
    return NO;
}

// ---------------- hook：UI 闸门 ----------------
// 注意：必须配套“未破解授权”的底板 OwnLive_v8_base.dylib
//      （v7 里 RuntimeOK 被改成 8 字节，inline hook 会覆盖到相邻函数）
static BOOL (*orig_GateOK)(void);

static BOOL my_GateOK(void) {
    return licenseOK();
}

// ---------------- hook：状态行显示 ----------------
static id (*orig_Line)(void);

static id my_Line(void) {
    if (!licenseOK()) return @"未激活";
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSInteger left = parseLicense([d stringForKey:kKeyLicense],
                                  [d stringForKey:kKeySig]);
    if (left >= 9999) return @"长期授权";
    return [NSString stringWithFormat:@"剩余 %ld 天", (long)left];
}

// ---------------- hook：面板入口（UI 门） ----------------
static void (*orig_openPanel)(id, SEL);

static void my_openPanel(id self, SEL _cmd) {
    if (!licenseOK()) {
        askCard();
        return;
    }
    if (orig_openPanel) orig_openPanel(self, _cmd);
}

static void installHooks(void) {
    gBase = findBase("OwnLive");
    if (!gBase) return;

    if (!orig_RuntimeOK) {
        MSHookFunction((void *)(gBase + 0x318A8),
                       (void *)my_RuntimeOK, (void **)&orig_RuntimeOK);
    }
    if (!orig_GateOK) {
        MSHookFunction((void *)(gBase + 0x31834),
                       (void *)my_GateOK, (void **)&orig_GateOK);
    }
    if (!orig_Line) {
        MSHookFunction((void *)(gBase + 0x31A58),
                       (void *)my_Line, (void **)&orig_Line);
    }

    Class oc = objc_getClass("OLOverlay");
    if (oc && !orig_openPanel) {
        Method m = class_getInstanceMethod(oc, @selector(openPanel));
        if (m) {
            orig_openPanel = (void (*)(id, SEL))method_getImplementation(m);
            method_setImplementation(m, (IMP)my_openPanel);
        }
    }
}

__attribute__((constructor))
static void init_card(void) {
    // 等 ownlive 加载（最多重试 20 次，每次 1 秒）
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        for (int i = 0; i < 20; i++) {
            usleep(500 * 1000);
            if (findBase("OwnLive")) { installHooks(); return; }
        }
    });
}

