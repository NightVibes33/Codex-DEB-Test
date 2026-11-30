#import "IOSMCPLocalization.h"

@interface IOSMCPLocalizationAnchor : NSObject
@end
@implementation IOSMCPLocalizationAnchor
@end

NSString *IOSMCPLocalizedString(NSString *key) {
    // English only: UI keys are the English text itself; long strings (e.g. MCP_PROMPT) live in en.lproj.
    NSBundle *bundle = [NSBundle bundleForClass:IOSMCPLocalizationAnchor.class];
    NSString *englishPath = [bundle pathForResource:@"en" ofType:@"lproj"];
    NSBundle *english = englishPath ? [NSBundle bundleWithPath:englishPath] : nil;
    return [english localizedStringForKey:key value:key table:nil] ?: key;
}
