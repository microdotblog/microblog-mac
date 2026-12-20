#import <Cocoa/Cocoa.h>

@interface MBPostStatusView : NSView

@property (copy, nonatomic) NSDictionary* status;

+ (BOOL) isValidStatus:(NSDictionary *)status;

@end
