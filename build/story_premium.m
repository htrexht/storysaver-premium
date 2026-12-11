// story_premium.m  —  StorySaver 9.0 premium unlock tweak (RevenueCat)
// Bundle id: com.rp.story.saver.insta
//
// Strategy: StorySaver gates premium via RevenueCat (Purchases.framework bundled).
// The premium check is: RCCustomerInfo.entitlements.active[entitlementID].isActive
//
// This dylib swizzles RevenueCat so that any queried entitlement resolves to an
// active entitlement, thereby unlocking all premium options.
//
// Entitlement candidates observed in the binary:
//   com.revenuecat.product_1, com.revenuecat.product_2, com.revenuecat.product_3
//   LifetimeAnnual
// Plus generic fallbacks: premium / pro / lifetime / gold / vip
//
// Mode file (optional): write a single integer to Documents/.story_premium_mode.txt
//   0 = default (logging only / force active)
//   1 = force active entitlements for all candidate IDs
//   any other / missing = 0

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#define SPLOG(fmt, ...) NSLog((@"[storypremium] " fmt), ##__VA_ARGS__)

static int g_entPatched = 0, g_infoPatched = 0, g_custPatched = 0, g_calls = 0;
static int g_mode = 0;
static id g_activeEntitlementInfo = nil;
static Class RCEntitlementInfoCls = Nil;

// ---------- candidate entitlement identifiers ----------
static NSArray *SPEntitlementIDs(void) {
    return @[
        @"com.revenuecat.product_1",
        @"com.revenuecat.product_2",
        @"com.revenuecat.product_3",
        @"LifetimeAnnual",
        @"premium", @"pro", @"lifetime", @"gold", @"vip",
    ];
}

// ---------- mode ----------
static int sp_mode(void) {
    static int cached = -1;
    static NSDate *lastRead = nil;
    NSDate *now = [NSDate date];
    if (cached >= 0 && lastRead && [now timeIntervalSinceDate:lastRead] < 3.0) return cached;
    int m = 0;
    @try {
        NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
        NSString *path = [docs stringByAppendingPathComponent:@".story_premium_mode.txt"];
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        if (text) m = [[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] intValue];
    } @catch (NSException *e) { (void)e; }
    if (m < 0 || m > 1) m = 0;
    cached = m; lastRead = now;
    return m;
}

static void sp_writeMarker(void) {
    @try {
        NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
        NSString *path = [docs stringByAppendingPathComponent:@".story_premium_loaded.txt"];
        NSString *s = [NSString stringWithFormat:@"storypremium v1\nmode=%d\nentPatched=%d infoPatched=%d custPatched=%d\nts=%f\n",
                       sp_mode(), g_entPatched, g_infoPatched, g_custPatched,
                       [[NSDate date] timeIntervalSince1970]];
        [s writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    } @catch (NSException *e) { (void)e; }
}

// ---------- RCEntitlementInfo.isActive -> always YES ----------
static IMP imp_ei_isActive = nil;
static BOOL sp_ei_isActive(id self, SEL _cmd) {
    return YES;
}

// ---------- RCEntitlementInfos.objectForKeyedSubscript: -> active entitlement for any key ----------
static IMP imp_ei_subscript = nil;
static id sp_ei_objectForKeyedSubscript(id self, SEL _cmd, id key) {
    if (!g_activeEntitlementInfo && RCEntitlementInfoCls) {
        g_activeEntitlementInfo = [[RCEntitlementInfoCls alloc] init];
        if (g_activeEntitlementInfo && key) {
            [g_activeEntitlementInfo setValue:key forKey:@"identifier"];
        }
    }
    if (sp_mode() == 1 && g_activeEntitlementInfo) {
        SPLOG(@"entitlements[%@] -> ACTIVE", key);
        return g_activeEntitlementInfo;
    }
    if (imp_ei_subscript) return ((id(*)(id, SEL, id))imp_ei_subscript)(self, _cmd, key);
    return nil;
}

// ---------- RCEntitlementInfos.active -> dictionary of active entitlements ----------
static IMP imp_ei_active = nil;
static id sp_ei_active(id self, SEL _cmd) {
    if (sp_mode() == 1 && g_activeEntitlementInfo) {
        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        for (NSString *id in SPEntitlementIDs()) {
            dict[id] = g_activeEntitlementInfo;
        }
        SPLOG(@"entitlements.active -> %ld entries", (long)dict.count);
        return dict;
    }
    if (imp_ei_active) return ((id(*)(id, SEL))imp_ei_active)(self, _cmd);
    return nil;
}

// ---------- RCCustomerInfo.entitlements -> never nil ----------
static IMP imp_cust_entitlements = nil;
static id sp_cust_entitlements(id self, SEL _cmd) {
    id ent = imp_cust_entitlements ? ((id(*)(id, SEL))imp_cust_entitlements)(self, _cmd) : nil;
    if (!ent) {
        Class cls = objc_getClass("RCEntitlementInfos");
        if (cls) ent = [[cls alloc] init];
    }
    return ent;
}

// ---------- class discovery by suffix ----------
static Class sp_findClassBySuffix(const char *suffix) {
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return Nil;
    Class *classes = (Class *)malloc(sizeof(Class) * count);
    if (!classes) return Nil;
    count = objc_getClassList(classes, count);
    Class exact = Nil, suffixed = Nil;
    size_t slen = strlen(suffix);
    for (int i = 0; i < count; i++) {
        const char *name = class_getName(classes[i]);
        if (!name) continue;
        if (strcmp(name, suffix) == 0 && !exact) { exact = classes[i]; continue; }
        size_t nlen = strlen(name);
        if (nlen > slen && strcmp(name + nlen - slen, suffix) == 0 && !suffixed) suffixed = classes[i];
    }
    free(classes);
    return exact ? exact : suffixed;
}

static void sp_patch(Class cls, const char *selName, IMP newImp, IMP *saved, int *flag) {
    if (!cls) return;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { SPLOG(@"method %s not found on %s", selName, class_getName(cls)); return; }
    IMP cur = method_getImplementation(m);
    if (cur == newImp) { if (flag) *flag = 1; return; }
    if (saved && !*saved) *saved = cur;
    method_setImplementation(m, newImp);
    if (flag) *flag = 1;
    SPLOG(@"patched -[%s %s] %p -> %p", class_getName(cls), selName, (void *)cur, (void *)newImp);
}

static void sp_applyHooks(void) {
    // RCEntitlementInfo.isActive -> YES (class-level, all instances)
    Class eiCls = objc_getClass("RCEntitlementInfo");
    if (!eiCls) eiCls = sp_findClassBySuffix("RCEntitlementInfo");
    RCEntitlementInfoCls = eiCls;
    if (eiCls) {
        sp_patch(eiCls, "isActive", (IMP)sp_ei_isActive, &imp_ei_isActive, &g_infoPatched);
    }

    // RCEntitlementInfos subscript + active
    Class eisCls = objc_getClass("RCEntitlementInfos");
    if (!eisCls) eisCls = sp_findClassBySuffix("RCEntitlementInfos");
    if (eisCls) {
        sp_patch(eisCls, "objectForKeyedSubscript:", (IMP)sp_ei_objectForKeyedSubscript, &imp_ei_subscript, &g_entPatched);
        sp_patch(eisCls, "active", (IMP)sp_ei_active, &imp_ei_active, NULL);
    }

    // RCCustomerInfo.entitlements -> never nil
    Class custCls = objc_getClass("RCCustomerInfo");
    if (!custCls) custCls = sp_findClassBySuffix("RCCustomerInfo");
    if (custCls) {
        sp_patch(custCls, "entitlements", (IMP)sp_cust_entitlements, &imp_cust_entitlements, &g_custPatched);
    }

    if (g_entPatched && g_infoPatched) {
        SPLOG(@"READY mode=%d (ent=%d info=%d cust=%d)", sp_mode(), g_entPatched, g_infoPatched, g_custPatched);
        sp_writeMarker();
    }
}

static void sp_scheduleRetries(void) {
    static int attempt = 0;
    if (g_entPatched && g_infoPatched) return;
    if (attempt++ >= 40) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        sp_applyHooks(); sp_scheduleRetries();
    });
}

__attribute__((constructor))
static void sp_init(void) {
    SPLOG(@"loaded pid=%d mode=%d", getpid(), sp_mode());
    sp_applyHooks();
    if (!(g_entPatched && g_infoPatched)) sp_scheduleRetries();
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                      object:nil queue:nil
                                                     usingBlock:^(NSNotification *n) {
                                                         (void)n; sp_applyHooks(); sp_writeMarker();
                                                     }];
}
