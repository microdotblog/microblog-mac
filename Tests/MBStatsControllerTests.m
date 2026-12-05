#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import "MBStatsController.h"

// Link with MBStatsController.m and Cocoa. Use isolated defaults and fake HTTP/keychain calls.
static NSUserDefaults* test_defaults;
static NSDate* test_date;
static NSString* test_username;
static NSString* test_token;
static NSUInteger submission_count;
static NSDictionary* submitted_stats;

@interface NSUserDefaults (StatsTests)
+ (NSUserDefaults *) statsTestDefaults;
@end
@implementation NSUserDefaults (StatsTests)
+ (NSUserDefaults *) statsTestDefaults
{
	return test_defaults;
}
@end

@interface NSDate (StatsTests)
+ (NSDate *) statsTestDate;
@end
@implementation NSDate (StatsTests)
+ (NSDate *) statsTestDate
{
	return test_date;
}
@end

@interface RFSettings : NSObject
+ (NSString *) stringForKey:(NSString *)key;
@end
@implementation RFSettings
+ (NSString *) stringForKey:(NSString *)key
{
	return test_username;
}
@end

@interface SAMKeychain : NSObject
+ (NSString *) passwordForService:(NSString *)service account:(NSString *)account;
@end
@implementation SAMKeychain
+ (NSString *) passwordForService:(NSString *)service account:(NSString *)account
{
	return test_token;
}
@end

@interface RFClient : NSObject
- (instancetype) initWithPath:(NSString *)path;
- (id) postWithObject:(id)object completion:(void (^)(id response))completion;
@end
@implementation RFClient
- (instancetype) initWithPath:(NSString *)path
{
	self = [super init];
	NSCAssert([path isEqualToString:@"/account/stats"], @"Only submit to the stats endpoint");
	return self;
}
- (id) postWithObject:(id)object completion:(void (^)(id response))completion
{
	NSCAssert([NSThread isMainThread], @"Serialize submissions on the main thread");
	submission_count += 1;
	submitted_stats = object;
	// Leave the request pending to exercise throttling independently of its result.
	return nil;
}
@end

int main(void)
{
	@autoreleasepool {
		NSString* suite_name = [@"MicroblogStatsTests." stringByAppendingString:NSUUID.UUID.UUIDString];
		test_defaults = [[NSUserDefaults alloc] initWithSuiteName:suite_name];
		test_date = [NSDate dateWithTimeIntervalSince1970:1800000000];
		Method defaults_method = class_getClassMethod(NSUserDefaults.class, @selector(standardUserDefaults));
		Method test_defaults_method = class_getClassMethod(NSUserDefaults.class, @selector(statsTestDefaults));
		Method date_method = class_getClassMethod(NSDate.class, @selector(date));
		Method test_date_method = class_getClassMethod(NSDate.class, @selector(statsTestDate));
		method_exchangeImplementations(defaults_method, test_defaults_method);
		method_exchangeImplementations(date_method, test_date_method);
		@try {
			MBStatsController* controller = [[MBStatsController alloc] init];
			[controller sendStats];
			NSCAssert(submission_count == 0 && [test_defaults objectForKey:@"StatsLastSubmissionDate"] == nil, @"No account must not submit or consume the hourly allowance");
			test_username = @"test-user";
			[controller sendStats];
			NSCAssert(submission_count == 0 && [test_defaults objectForKey:@"StatsLastSubmissionDate"] == nil, @"No token must not submit or consume the hourly allowance");
			test_token = @"test-token";
			[controller sendStats];
			NSCAssert(submission_count == 1, @"Submit the first signed-in request");
			NSCAssert([[test_defaults objectForKey:@"StatsLastSubmissionDate"] isEqual:test_date], @"Record the attempt before waiting for a response");
			NSCAssert([submitted_stats[@"install_id"] length] > 0 && submitted_stats[@"app_version"] != nil, @"Keep the existing stats payload");
			[controller sendStats];
			NSCAssert(submission_count == 1, @"Repeated foreground events must not duplicate a pending request");
			test_date = [test_date dateByAddingTimeInterval:3599];
			[controller sendStats];
			NSCAssert(submission_count == 1, @"Do not submit before a full hour has elapsed");
			test_date = [test_date dateByAddingTimeInterval:1];
			[controller sendStats];
			NSCAssert(submission_count == 2, @"Allow a foreground submission at the one-hour boundary");
			controller = [[MBStatsController alloc] init];
			[controller sendStats];
			NSCAssert(submission_count == 2, @"Persist the allowance across controller creation and app launches");
			test_date = [test_date dateByAddingTimeInterval:3600];
			test_token = nil;
			[controller sendStats];
			NSCAssert(submission_count == 2, @"Do not submit after signing out");
			test_token = @"test-token";
			[controller sendStats];
			NSCAssert(submission_count == 3, @"An unsigned activation must not block a later signed-in submission");
			[test_defaults setObject:@"invalid" forKey:@"StatsLastSubmissionDate"];
			[controller sendStats];
			NSCAssert(submission_count == 4, @"Recover safely from a malformed saved date");
			NSLog(@"Passed stats hourly throttle checks.");
		}
		@finally {
			method_exchangeImplementations(date_method, test_date_method);
			method_exchangeImplementations(defaults_method, test_defaults_method);
			[test_defaults removePersistentDomainForName:suite_name];
		}
	}
	return 0;
}
