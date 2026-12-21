#import <Cocoa/Cocoa.h>

@interface MBPostStatusView : NSView

@property (copy, nonatomic) NSDictionary* status;
@property (strong, nonatomic, readonly) NSButton* backButton;

+ (BOOL) isValidStatus:(NSDictionary *)status;
- (void) showMessage:(NSString *)message;

@end
