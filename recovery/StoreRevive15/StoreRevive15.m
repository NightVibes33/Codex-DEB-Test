#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

static UIViewController *SRPresenter(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.isKeyWindow || !window.rootViewController) continue;
            UIViewController *vc = window.rootViewController;
            while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
            return vc;
        }
    }
    return nil;
}
static void SRAlert(NSString *title, NSString *message) {
    UIViewController *vc = SRPresenter();
    if (!vc || [vc isKindOfClass:UIAlertController.class]) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:a animated:YES completion:nil];
}
static void SROpen(NSString *url) {
    NSURL *u = [NSURL URLWithString:url];
    if (u) [UIApplication.sharedApplication openURL:u options:@{} completionHandler:^(BOOL ok) {
        if (!ok) SRAlert(@"Unable to open", @"Open the link manually in Safari.");
    }];
}
static BOOL SRFreeCompatible(NSDictionary *item, NSString *os) {
    id price = item[@"price"], minimum = item[@"minimumOsVersion"], name = item[@"trackName"], link = item[@"trackViewUrl"];
    if (![price isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)price) == CFBooleanGetTypeID() || [price doubleValue] != 0.0) return NO;
    if (![minimum isKindOfClass:NSString.class] || ![minimum length] || [minimum compare:os options:NSNumericSearch] == NSOrderedDescending) return NO;
    if (![name isKindOfClass:NSString.class] || ![name length] || ![link isKindOfClass:NSString.class]) return NO;
    NSURL *url = [NSURL URLWithString:link];
    return [url.scheme.lowercaseString isEqualToString:@"https"] && [url.host.lowercaseString isEqualToString:@"apps.apple.com"];
}
static void SRSearch(NSString *term, NSString *country) {
    term = [term stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    country = [[country stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] uppercaseString];
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZ"] invertedSet];
    if (!term.length || country.length != 2 || [country rangeOfCharacterFromSet:invalid].location != NSNotFound) {
        SRAlert(@"Invalid search", @"Enter a search term and a two-letter storefront country code."); return;
    }
    NSURLComponents *parts = [NSURLComponents componentsWithString:@"https://itunes.apple.com/search"];
    parts.queryItems = @[[NSURLQueryItem queryItemWithName:@"term" value:term], [NSURLQueryItem queryItemWithName:@"country" value:country], [NSURLQueryItem queryItemWithName:@"entity" value:@"software"], [NSURLQueryItem queryItemWithName:@"limit" value:@"50"]];
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.timeoutIntervalForRequest = 15;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];
    [[session dataTaskWithURL:parts.URL completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger code = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        id root = (!error && code == 200 && data) ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSArray *results = [root isKindOfClass:NSDictionary.class] && [root[@"results"] isKindOfClass:NSArray.class] ? root[@"results"] : nil;
        NSMutableArray *matches = [NSMutableArray array];
        NSString *os = UIDevice.currentDevice.systemVersion;
        for (id item in results) {
            if ([item isKindOfClass:NSDictionary.class] && SRFreeCompatible(item, os)) [matches addObject:item];
            if (matches.count >= 8) break;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!results) { SRAlert(@"Search unavailable", @"Apple's public catalog did not return a valid response. Check the network and try again."); return; }
            if (!matches.count) { SRAlert(@"No matches", @"No free results with a reported compatible minimum iOS version were found. Try another search."); return; }
            UIViewController *vc = SRPresenter();
            if (!vc || [vc isKindOfClass:UIAlertController.class]) return;
            UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Free compatible apps" message:@"Catalog results only. Free apps may include in-app purchases; Apple's normal download authorization still applies." preferredStyle:UIAlertControllerStyleAlert];
            for (NSDictionary *item in matches) {
                [a addAction:[UIAlertAction actionWithTitle:item[@"trackName"] style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) { SROpen(item[@"trackViewUrl"]); }]];
            }
            [a addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:nil]];
            [vc presentViewController:a animated:YES completion:nil];
        });
    }] resume];
    [session finishTasksAndInvalidate];
}
@interface SRController : NSObject
@property(nonatomic,strong) NSHashTable<UIWindow *> *windows;
@end
@implementation SRController
- (void)attach:(NSNotification *)note {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (!w.isKeyWindow || [self.windows containsObject:w]) continue;
            UILongPressGestureRecognizer *gesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(openMenu:)];
            gesture.numberOfTouchesRequired = 3;
            gesture.minimumPressDuration = 0.8;
            gesture.cancelsTouchesInView = NO;
            [w addGestureRecognizer:gesture];
            [self.windows addObject:w];
        }
    }
}
- (void)openMenu:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    UIViewController *vc = SRPresenter();
    if (!vc || [vc isKindOfClass:UIAlertController.class]) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"StoreRevive15" message:@"Local diagnostics and free-app search. No account, payment, purchase or system-file changes." preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Clear shared response cache" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [NSURLCache.sharedURLCache removeAllCachedResponses];
        SRAlert(@"Shared cache cleared", @"Close and reopen the App Store. Private App Store caches and account records were not modified.");
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Find free apps" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        UIViewController *p = SRPresenter(); if (!p) return;
        UIAlertController *s = [UIAlertController alertControllerWithTitle:@"Free-app search" message:@"Search Apple's public catalog. Your search and country are sent to Apple." preferredStyle:UIAlertControllerStyleAlert];
        [s addTextFieldWithConfigurationHandler:^(UITextField *f) { f.placeholder = @"App name"; }];
        [s addTextFieldWithConfigurationHandler:^(UITextField *f) { f.placeholder = @"Country code"; f.text = NSLocale.currentLocale.countryCode ?: @"US"; f.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters; }];
        [s addAction:[UIAlertAction actionWithTitle:@"Search" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *q) { SRSearch(s.textFields[0].text ?: @"", s.textFields[1].text ?: @""); }]];
        [s addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [p presentViewController:s animated:YES completion:nil];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Tweak-conflict help" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        SRAlert(@"Isolate conflicting tweaks", @"In Settings > Choicy > Applications > App Store, disable tweak injection temporarily. Reopen the App Store. If it works, re-enable injection with individual tweaks disabled to find the conflict. Re-enable StoreRevive15 when done.");
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Billing help" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) { SROpen(@"https://support.apple.com/en-us/118284"); }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:a animated:YES completion:nil];
}
@end
static SRController *controller;
__attribute__((constructor)) static void SRStart(void) {
    @autoreleasepool {
        if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.AppStore"]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            controller = [SRController new]; controller.windows = [NSHashTable weakObjectsHashTable];
            [NSNotificationCenter.defaultCenter addObserver:controller selector:@selector(attach:) name:UIApplicationDidBecomeActiveNotification object:nil];
            [NSNotificationCenter.defaultCenter addObserver:controller selector:@selector(attach:) name:UIWindowDidBecomeKeyNotification object:nil];
            [controller attach:nil];
        });
    }
}
