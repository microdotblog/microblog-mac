# Run with: ruby Tests/ai_preferences_test.rb
# Exercise the Mac preference callbacks without account, network, or model access.
require 'tmpdir'

root = File.expand_path('..', __dir__)
def methods_from(root, file, *names)
	source = File.read(File.join(root, "Source/#{file}.m"))
	names.map do |name|
		source[/^[-+] \(\w+\) #{name}\b.*?^\}/m] or abort "Missing #{file} #{name}"
	end.join("\n")
end

activation = methods_from(root, 'RFAppDelegate', 'applicationDidBecomeActive')
save_token = methods_from(root, 'RFSettings', 'saveVerifiedToken')
interval = File.read(File.join(root, 'Source/RFPreferencesController.m'))[/^static NSTimeInterval const kAISettingsRefreshInterval = .*;$/] or abort 'Missing AI refresh interval'
prefs = methods_from(root, 'RFPreferencesController', 'setupRobotsGlobalSettings', 'recordAIRefreshForUsername', 'refreshAccountSettingsIfNeeded',
	'updateLocalAICheckboxEnabled', 'refreshAccountSettingsFromServer', 'aiGlobalCheckboxChecked',
	'aiCheckboxChecked', 'robotsDownloadDidFinishWithSuccess')
local = methods_from(root, 'MBRobotsModel', 'isLocalModelEnabled')
bookmark = methods_from(root, 'RFBookmarkController', 'canSummarizeBookmark')
editor = methods_from(root, 'RFPostController', 'summaryAccountDidChange', 'summaryTextDidChange',
	'updateGenerateEnabled', 'generateSummary', 'stopGeneratingSummary', 'scheduleSummaryCheck')

source = <<~OBJC
	#import "RFAccount.h"
	#import "RFConstants.h"
	#import "MBRobotsController.h"
	#import "UUHttpSession.h"
	#import "NSError+Extras.h"
	#import "RFMacros.h"
	#define dispatch_async(queue, ...) (__VA_ARGS__)()
	NSString* const kUUHttpSessionErrorDomain = @"UUHttpSessionErrorDomain";
	NSString* const kUUHttpSessionHttpErrorCodeKey = @"HttpErrorCode";
	@implementation UUHttpResponse
	- (NSString *) description { return @"Test response"; }
	- (NSString *) debugDescription { return self.description; }
	@end

	static RFAccount* active;
	static NSMutableDictionary* saved;
	static NSMutableDictionary* tokens;
	@interface SAMKeychain : NSObject
	@end
	@implementation SAMKeychain
	+ (NSString *) passwordForService:(NSString *)service account:(NSString *)username { return tokens[username]; }
	+ (BOOL) setPassword:(NSString *)password forService:(NSString *)service account:(NSString *)username
	{
		tokens[username] = password;
		return YES;
	}
	@end
	static NSString* const kIsUsingAI = @"IsUsingAI";
	static NSString* const kIsCrosspostingReset = @"IsCrosspostingReset";
	static NSMutableDictionary* resets;
	@interface RFSettings : NSObject
	@end
	@implementation RFSettings
	#{save_token}
	+ (RFAccount *) defaultAccount { return active; }
	+ (NSMutableDictionary *) valuesForKey:(NSString *)key { return [key isEqual:kIsCrosspostingReset] ? resets : saved; }
	+ (BOOL) boolForKey:(NSString *)key { return [self boolForKey:key account:active]; }
	+ (BOOL) boolForKey:(NSString *)key account:(RFAccount *)account { return [[self valuesForKey:key][account.username] boolValue]; }
	+ (void) setBool:(BOOL)value forKey:(NSString *)key account:(RFAccount *)account { [self valuesForKey:key][account.username] = @(value); }
	@end
	static NSString* alert;
	@interface NSAlert (Test)
	@end
	@implementation NSAlert (Test)
	+ (void) rf_showOneButtonAlert:(NSString *)title message:(NSString *)message button:(NSString *)button completionHandler:(id)handler
	{
		alert = message ?: title;
	}
	@end

	static UUHttpSessionResponseHandler verify, save, generate, poll;
	static NSInteger verify_count;
	@interface RFClient : NSObject
	@property (copy) NSString* path;
	@end
	@implementation RFClient
	- (instancetype) initWithPath:(NSString *)path
	{
		self = [super init];
		self.path = path;
		return self;
	}
	- (instancetype) initWithFormat:(NSString *)format, ...
	{
		return [self initWithPath:format];
	}
	- (void) getWithCompletion:(UUHttpSessionResponseHandler)handler { poll = [handler copy]; }
	- (void) postWithParams:(NSDictionary *)args completion:(UUHttpSessionResponseHandler)handler
	{
		if ([self.path isEqual:@"/account/verify"]) {
			verify_count++;
			verify = [handler copy];
		}
		else if ([self.path hasSuffix:@"/summarize"]) {
			generate = [handler copy];
		}
		else {
			NSCAssert([self.path isEqual:@"/account/ai"] && args[@"is_using_ai"], @"Expected AI save");
			save = [handler copy];
		}
	}
	@end
	static UUHttpResponse* Response(NSInteger status, id payload)
	{
		UUHttpResponse* response = [UUHttpResponse new];
		response.httpResponse = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://example.com"] statusCode:status HTTPVersion:nil headerFields:nil];
		response.parsedResponse = payload;
		if (status >= 400) {
			response.httpError = [NSError errorWithDomain:kUUHttpSessionErrorDomain code:UUHttpSessionErrorHttpError userInfo:nil];
		}
		return response;
	}

	static BOOL enabled, installed;
	NSString* const MBRobotsModelBaseURLString = @"https://example.com/";
	@interface TestDefaults : NSObject
	@end
	@implementation TestDefaults
	+ (instancetype) standardUserDefaults { return [self new]; }
	- (BOOL) boolForKey:(NSString *)key { return enabled; }
	- (void) setBool:(BOOL)value forKey:(NSString *)key { enabled = value; }
	@end
	#define NSUserDefaults TestDefaults
	@interface MBRobotsModel : NSObject
	@end
	@implementation MBRobotsModel
	+ (BOOL) isLocalModelAvailable { return installed; }
	+ (void) unloadModel {}
	+ (void) preloadModelWithCompletion:(void (^)(BOOL))handler { handler(YES); }
	#{local}
	@end
	@interface Control : NSObject
	@property BOOL enabled, hidden, animating;
	@property NSInteger state;
	@property (copy) NSString* string;
	@end
	@implementation Control
	- (void) startAnimation:(id)sender { self.animating = YES; }
	- (void) stopAnimation:(id)sender { self.animating = NO; }
	@end
	#{interval}
	@interface Preferences : NSObject
	@property NSUInteger aiSettingsRequestID;
	@property BOOL isRobotsMachineSupported;
	@property (strong) MBRobotsController* robotsController;
	@property (strong) NSMutableDictionary* pendingAISettings;
	@property (strong) NSMutableDictionary* lastAIRefreshDates;
	@property (strong) Control *robotsGlobalCheckbox, *robotsGlobalSpinner, *robotsCheckbox;
	@end
	@implementation Preferences
	- (void) hideRobotsDownloadProgress {}
	- (void) updateRobotsStatusForEnabledModel {}
	- (void) updateRobotsSettings {}
	- (void) enableLocalRobotsModel { NSCAssert(NO, @"Disabled control must not start a download"); }
	- (void) disableLocalRobotsModel { NSCAssert(NO, @"Global opt-out must not delete local model files"); }
	#{prefs}
	#{bookmark}
	@end

	@interface App : NSObject
	@property (strong) Preferences* prefsController;
	@property BOOL hasCompletedInitialActivation, hasPerformedDeferredAccountSetup;
	@end
	@implementation App
	- (void) showMainWindow:(id)sender {}
	- (void) setupBookmarks {}
	- (App *) statsController { return self; }
	- (void) sendStats {}
	#{activation}
	@end

	static NSInteger const kMaxSummaryChecks = 2;
	@interface Editor : NSObject
	@property BOOL hasClosed;
	@property (strong) RFClient* summaryClient;
	@property (strong) NSTimer* summaryTimer;
	@property (strong) Control *generateSummaryButton, *summaryProgress, *summaryTextView;
	@property (strong) NSLayoutConstraint* summaryTextHeightConstraint;
	@end
	@implementation Editor
	- (NSString *) currentText { return @"Draft"; }
	- (NSString *) currentDestinationUID { return @"https://example.com"; }
	- (void) updateEditedState {}
	#{editor}
	@end

	int main(void)
	{
		@autoreleasepool {
			RFAccount* a = [RFAccount new];
			a.username = @"a";
			RFAccount* b = [RFAccount new];
			b.username = @"b";
			active = a;
			saved = [@{ @"a": @YES, @"b": @YES } mutableCopy];
			resets = [NSMutableDictionary dictionary];
			tokens = [@{ @"a": @"test", @"b": @"other" } mutableCopy];
			Preferences* p = [Preferences new];
			p.pendingAISettings = [NSMutableDictionary dictionary];
			p.lastAIRefreshDates = [NSMutableDictionary dictionary];

			// Activate before the Preferences window or its controls exist.
			App* app = [App new];
			app.prefsController = p;
			[p recordAIRefreshForUsername:a.username];
			[app applicationDidBecomeActive:nil];
			p.lastAIRefreshDates[a.username] = [NSDate dateWithTimeIntervalSinceNow:-299];
			[app applicationDidBecomeActive:nil];
			NSCAssert(verify_count == 0, @"Reuse launch verification for five minutes");
			p.lastAIRefreshDates[a.username] = [NSDate dateWithTimeIntervalSinceNow:-300];
			[app applicationDidBecomeActive:nil];
			[app applicationDidBecomeActive:nil];
			NSCAssert(verify_count == 1, @"Refresh once after five minutes, even while a request is pending");
			verify(Response(200, @{ @"username": @"a", @"token": @"rotated", @"is_using_ai": @NO }));
			NSCAssert([tokens[@"a"] isEqual:@"rotated"] && [tokens[@"b"] isEqual:@"other"], @"Keep the replacement token for this account only");
			NSCAssert(![saved[@"a"] boolValue], @"Apply a remote change with Preferences closed");
			active = b;
			[app applicationDidBecomeActive:nil];
			NSCAssert(verify_count == 2, @"Another account has its own refresh interval");
			verify(Response(503, nil));
			[app applicationDidBecomeActive:nil];
			active = nil;
			[app applicationDidBecomeActive:nil];
			active = a;
			[app applicationDidBecomeActive:nil];
			NSCAssert(verify_count == 2, @"Throttle failures and account switches, and skip signed-out activations");
			[p refreshAccountSettingsFromServer];
			NSCAssert(verify_count == 3, @"A manual refresh bypasses the foreground throttle");
			verify(Response(200, @{ @"username": @"a", @"is_using_ai": @YES }));

			p.robotsGlobalCheckbox = [Control new];
			p.robotsGlobalSpinner = [Control new];
			p.robotsCheckbox = [Control new];
			p.isRobotsMachineSupported = YES;
			Control* box = p.robotsGlobalCheckbox;
			__block NSInteger changes = 0;
			[[NSNotificationCenter defaultCenter] addObserverForName:kRefreshAccountsNotification object:nil queue:nil usingBlock:^(NSNotification* note) {
				changes++;
				[p setupRobotsGlobalSettings];
			}];

			enabled = YES;
			installed = YES;
			[p setupRobotsGlobalSettings];
			NSCAssert(p.robotsCheckbox.enabled && p.robotsCheckbox.state && [p canSummarizeBookmark], @"Both AI preferences are on");
			[p refreshAccountSettingsFromServer];
			UUHttpSessionResponseHandler old_verify = verify;
			[app applicationDidBecomeActive:nil];
			NSCAssert(verify == old_verify, @"Opening the AI pane already refreshed the setting");
			box.state = NSControlStateValueOff;
			[p aiGlobalCheckboxChecked:nil];
			[p setupRobotsGlobalSettings];
			p.lastAIRefreshDates[a.username] = [NSDate dateWithTimeIntervalSinceNow:-300];
			[app applicationDidBecomeActive:nil];
			NSCAssert(verify == old_verify, @"An activation cannot start verification during a save");
			[p refreshAccountSettingsFromServer];
			NSCAssert(verify == old_verify && !box.enabled && !box.state && p.robotsGlobalSpinner.animating, @"Keep pending state through refresh");
			NSCAssert(!p.robotsCheckbox.enabled, @"Lock local AI while saving the global setting");
			NSCAssert([saved[@"a"] boolValue] && changes == 0, @"Wait for server confirmation");
			save(Response(403, @{ @"error": @"AI cannot be turned off during the trial." }));
			NSCAssert(box.enabled && box.state && !p.robotsGlobalSpinner.animating && changes == 0, @"Restore the last confirmed setting");
			NSCAssert(p.robotsCheckbox.enabled && p.robotsCheckbox.state, @"Restore local AI after a rejected opt-out");
			NSCAssert([alert containsString:@"trial"], @"Explain a server rejection");
			verify(Response(200, @{ @"username": @"a", @"is_using_ai": NSNull.null }));
			NSCAssert(box.state && changes == 0, @"Ignore null flags");

			box.state = NSControlStateValueOff;
			[p aiGlobalCheckboxChecked:nil];
			save(Response(200, @{}));
			old_verify(Response(200, @{ @"username": @"a", @"is_using_ai": @YES }));
			NSCAssert(![saved[@"a"] boolValue] && box.enabled && !box.state && changes == 1, @"Ignore stale verification after a successful save");
			NSCAssert(!p.robotsCheckbox.enabled && !p.robotsCheckbox.state && enabled && ![p canSummarizeBookmark], @"Global opt-out overrides the saved local preference");
			p.robotsCheckbox.state = NSControlStateValueOn;
			[p aiCheckboxChecked:nil];
			NSCAssert(!p.robotsCheckbox.state, @"Ignore attempts to toggle local AI when global AI is off");

			for (UUHttpResponse* failure in @[ Response(200, @"unexpected"), Response(200, @{ @"error": @"Rejected" }), Response(502, nil), Response(0, nil) ]) {
				alert = nil;
				box.state = NSControlStateValueOn;
				[p aiGlobalCheckboxChecked:nil];
				NSCAssert(!p.robotsCheckbox.enabled, @"Wait for a confirmed global opt-in");
				save(failure);
				NSCAssert(alert && box.enabled && !box.state && changes == 1, @"Failed enable must roll back and notify the user");
			}
			verify(Response(200, @{ @"username": @"b", @"is_using_ai": @YES }));
			NSCAssert(!box.state && changes == 1, @"Ignore a response for another user");
			[p refreshAccountSettingsFromServer];
			active = b;
			[p setupRobotsGlobalSettings];
			NSCAssert(p.robotsCheckbox.enabled && p.robotsCheckbox.state && [p canSummarizeBookmark], @"Use the active account's global preference");
			verify(Response(200, @{ @"username": @"a", @"is_using_ai": @NO }));
			NSCAssert(box.state && [saved[@"b"] boolValue], @"Never apply a refresh to another account");
			box.state = NSControlStateValueOff;
			[p aiGlobalCheckboxChecked:nil];
			active = a;
			[p setupRobotsGlobalSettings];
			save(Response(200, @{}));
			NSCAssert(![saved[@"b"] boolValue] && box.enabled && changes == 1, @"Commit to the original account only");

			alert = nil;
			NSCAssert(!p.robotsCheckbox.enabled && ![p canSummarizeBookmark], @"Switching back restores the opt-out");
			[p refreshAccountSettingsFromServer];
			verify(Response(200, @{ @"username": @"a", @"is_using_ai": @YES }));
			NSCAssert(p.robotsCheckbox.enabled && p.robotsCheckbox.state && [p canSummarizeBookmark], @"Re-enabling global AI restores the local preference");
			enabled = NO;
			NSCAssert(![p canSummarizeBookmark], @"Installed files alone do not enable inference");
			p.robotsCheckbox.state = NSControlStateValueOn;
			[p robotsDownloadDidFinishWithSuccess:YES cancelled:NO error:nil];
			NSCAssert([p canSummarizeBookmark], @"A successful download allows local AI with account consent");
			installed = NO;
			NSCAssert(![p canSummarizeBookmark], @"The model must also be installed");
			NSError* error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil];
			[p robotsDownloadDidFinishWithSuccess:NO cancelled:NO error:error];
			NSCAssert(!enabled && !p.robotsCheckbox.state && [alert isEqual:error.localizedDescription], @"Explain download errors");
			alert = nil;
			[p robotsDownloadDidFinishWithSuccess:NO cancelled:YES error:nil];
			NSCAssert(!alert, @"Cancellation is silent");

			// Feed late delegate calls to a retry. Neither test task is resumed.
			MBRobotsController* download = [MBRobotsController new];
			NSURLSession* session = [download valueForKey:@"session"];
			NSURL* url = [NSURL URLWithString:MBRobotsModelBaseURLString];
			NSURLSessionDataTask* previous = [session dataTaskWithURL:url];
			NSURLSessionDataTask* retry = [session dataTaskWithURL:url];
			[download setValue:retry forKey:@"currentTask"];
			[download setValue:@YES forKey:@"isDownloading"];
			id<NSURLSessionDataDelegate> delegate = (id)download;
			[delegate URLSession:session dataTask:previous didReceiveResponse:Response(500, nil).httpResponse completionHandler:^(NSURLSessionResponseDisposition disposition) {
				NSCAssert(disposition == NSURLSessionResponseCancel, @"Reject an obsolete download response");
			}];
			[delegate URLSession:session dataTask:previous didReceiveData:[@"obsolete" dataUsingEncoding:NSUTF8StringEncoding]];
			[delegate URLSession:session task:previous didCompleteWithError:error];
			NSCAssert(download.isDownloading && ![download valueForKey:@"currentError"] && ![[download valueForKey:@"currentReceivedBytes"] longLongValue], @"Old callbacks must not affect the retry");
			p.robotsController = download;
			p.robotsCheckbox.state = NSControlStateValueOn;
			[p refreshAccountSettingsFromServer];
			verify(Response(200, @{ @"username": @"a", @"is_using_ai": @NO }));
			NSCAssert(!download.isDownloading && !p.robotsCheckbox.enabled && !p.robotsCheckbox.state, @"Remote opt-out cancels the download");
			[p robotsDownloadDidFinishWithSuccess:YES cancelled:NO error:nil];
			NSCAssert(!enabled, @"Ignore late download completion");
			[session invalidateAndCancel];

			Editor* editor = [Editor new];
			editor.generateSummaryButton = [Control new];
			editor.summaryProgress = [Control new];
			editor.summaryTextView = [Control new];
			[[NSNotificationCenter defaultCenter] addObserver:editor selector:@selector(summaryAccountDidChange:) name:kRefreshAccountsNotification object:nil];
			[editor generateSummary:nil];
			NSCAssert(!generate, @"Block draft submission while AI is off");
			box.state = NSControlStateValueOn;
			p.isRobotsMachineSupported = NO;
			[p aiGlobalCheckboxChecked:nil];
			save(Response(200, @{}));
			NSCAssert(!p.robotsCheckbox.enabled, @"Keep the hardware requirement when global AI is enabled");
			NSCAssert(editor.generateSummaryButton.enabled && !editor.generateSummaryButton.hidden, @"Refresh an open editor on enable");
			[editor generateSummary:nil];
			generate(Response(200, @{}));
			[editor.summaryTimer fire];
			box.state = NSControlStateValueOff;
			[p aiGlobalCheckboxChecked:nil];
			save(Response(200, @{}));
			poll(Response(200, @{ @"latest": @{ @"summary": @"stale" } }));
			NSCAssert(editor.generateSummaryButton.hidden && !editor.summaryProgress.animating && !editor.summaryTimer && !editor.summaryTextView.string, @"Opt-out stops polling and discards late summaries");
			[p refreshAccountSettingsFromServer];
			verify(Response(200, @{ @"username": @"a", @"is_using_ai": @YES }));
			[editor generateSummary:nil];
			generate(Response(200, @{}));
			[editor.summaryTimer fire];
			poll(Response(200, @{ @"latest": @{ @"summary": @"" } }));
			[editor.summaryTimer fire];
			poll(Response(200, @{ @"latest": @{ @"summary": @"ready" } }));
			NSCAssert([editor.summaryTextView.string isEqual:@"ready"] && !editor.summaryTimer, @"Keep normal summary generation working");
			[p refreshAccountSettingsFromServer];
			tokens[@"a"] = @"signed-in-again";
			verify(Response(200, @{ @"username": @"a", @"token": @"stale" }));
			NSCAssert([tokens[@"a"] isEqual:@"signed-in-again"], @"A late background refresh cannot undo a new sign-in");
			// Cross-posting shares the foreground verification without needing an AI change.
			[p refreshAccountSettingsFromServer];
			NSInteger before_reset = changes;
			verify(Response(200, @{ @"username": @"a", @"is_crossposting_reset": @YES }));
			NSCAssert([resets[@"a"] boolValue] && !resets[@"b"] && changes == before_reset + 1, @"Show the alert for the affected account");
			NSInteger before_return = verify_count;
			[app applicationDidBecomeActive:nil];
			NSCAssert(verify_count == before_return + 1, @"Recheck immediately when returning from the browser");
			verify(Response(503, nil));
			NSCAssert([resets[@"a"] boolValue], @"A failed check must not clear the reset alert");
			active = b;
			[app applicationDidBecomeActive:nil];
			NSCAssert(verify_count == before_return + 1 && ![RFSettings boolForKey:kIsCrosspostingReset], @"A reset does not follow the user to another account");
			active = a;
			[app applicationDidBecomeActive:nil];
			verify(Response(200, @{ @"username": @"a" }));
			NSCAssert(![resets[@"a"] boolValue] && changes == before_reset + 2, @"A successful verification without the flag clears the alert");
			[app applicationDidBecomeActive:nil];
			NSCAssert(verify_count == before_return + 2, @"Resume normal refresh intervals after reauthorization");
			resets[@"a"] = @YES;
			[app applicationDidBecomeActive:nil];
			verify(Response(200, @{ @"username": @"a", @"is_crossposting_reset": @NO }));
			NSCAssert(![resets[@"a"] boolValue], @"An explicit false also clears the alert");
			NSLog(@"AI preference and cross-posting checks passed.");
		}
		return 0;
	}
OBJC

Dir.mktmpdir('microblog-ai-') do |directory|
	path = File.join(directory, 'ai.m')
	binary = File.join(directory, 'ai')
	File.write(path, source)
	Dir.chdir(root) do
		abort 'Compilation failed' unless system('xcrun', 'clang', '-fobjc-arc', '-framework', 'Cocoa', '-ISource',
			'-IShared/UUToolbox', path, 'Source/RFAccount.m', 'Source/MBRobotsController.m', 'Source/NSError+Extras.m', '-o', binary)
		abort 'AI preference tests failed' unless system(binary)
	end
end
