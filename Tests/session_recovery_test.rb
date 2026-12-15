# Run with: ruby Tests/session_recovery_test.rb
# Exercise the real navigation and sign-in callbacks without network, Keychain, or account access.
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)

def method_from(file, selector)
	source = File.read(File.join(ROOT, "Source/#{file}.m"))
	source[/^[-+] \([^)]+\) #{Regexp.escape(selector)}[^\n]*\n\{.*?^\}/m] or abort "Missing #{file} #{selector}"
end

source = <<~OBJC
	#import "RFAccount.h"
	#import "RFConstants.h"
	#import "RFSettings.h"
	#import "RFMacros.h"
	#define dispatch_async(queue, ...) (__VA_ARGS__)()

	@interface WebFrame : NSObject
	@property (strong) NSURLResponse* response;
	@property (copy) NSString* html;
	@end
	@implementation WebFrame
	- (WebFrame *) dataSource { return self; }
	- (void) loadHTMLString:(NSString *)html baseURL:(NSURL *)url { self.html = html; }
	- (void) load:(NSString *)url status:(NSInteger)status
	{
		self.html = nil;
		self.response = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:url] statusCode:status HTTPVersion:nil headerFields:nil];
	}
	@end
	@interface WebView : NSObject
	@property (strong) WebFrame* mainFrame;
	@end
	@implementation WebView
	@end

	static NSMutableArray* cookies;
	@interface TestCookieStorage : NSObject
	@end
	@implementation TestCookieStorage
	+ (instancetype) sharedHTTPCookieStorage { return [self new]; }
	- (NSArray *) cookiesForURL:(NSURL *)url
	{
		NSCAssert([url.host isEqual:@"micro.blog"], @"Only reset the Micro.blog web session");
		return [cookies copy];
	}
	- (void) deleteCookie:(NSHTTPCookie *)cookie { [cookies removeObject:cookie]; }
	@end

	static NSInteger reloads, errors;
	@interface RFTimelineController : NSObject
	@property (strong) WebView *currentWebView, *signInWebView;
	@property (strong) RFAccount* selectedAccount;
	@property (strong) id postController;
	@property (strong) NSWindow* window;
	@property BOOL shouldSignInForTimeline, completed;
	@end
	@implementation RFTimelineController
	- (void) showWindow:(id)sender {}
	- (void) completeInitialHybridLoad { self.completed = YES; }
	- (void) setupUser {}
	- (void) showTimeline:(id)sender { reloads++; }
	#define NSHTTPCookieStorage TestCookieStorage
	#{method_from('RFTimelineController', 'reloadForCurrentAccount')}
	#undef NSHTTPCookieStorage
	#{method_from('RFTimelineController', 'retrySignInForAccount:')}
	#{method_from('RFTimelineController', 'showSignInRequiredInFrame:')}
	#{method_from('RFTimelineController', 'webView:(WebView *)webView didCommitLoadForFrame:')}
	@end

	static RFAccount* active;
	static NSMutableDictionary* tokens;
	@interface SAMKeychain : NSObject
	@end
	@implementation SAMKeychain
	+ (NSString *) passwordForService:(NSString *)service account:(NSString *)username { return tokens[username]; }
	+ (BOOL) setPassword:(NSString *)token forService:(NSString *)service account:(NSString *)username
	{
		tokens[username] = token;
		return YES;
	}
	@end

	#define RFSettings TestSettings
	@interface TestSettings : NSObject
	@end
	@implementation TestSettings
	+ (RFAccount *) defaultAccount { return active; }
	+ (NSString *) stringForKey:(NSString *)key { return active.username; }
	+ (void) addAccount:(RFAccount *)account {}
	+ (void) setString:(NSString *)value forKey:(NSString *)key account:(RFAccount *)account {}
	+ (void) setBool:(BOOL)value forKey:(NSString *)key account:(RFAccount *)account {}
	#{method_from('RFSettings', 'saveVerifiedToken:')}
	@end

	@interface UUHttpRequest : NSObject
	@property (copy) NSDictionary* headerFields;
	@end
	@implementation UUHttpRequest
	@end
	@interface UUHttpResponse : NSObject
	@property (strong) NSHTTPURLResponse* httpResponse;
	@property (strong) NSError* httpError;
	@property (strong) id parsedResponse;
	@end
	@implementation UUHttpResponse
	@end
	static UUHttpResponse* reply;
	@interface RFClient : NSObject
	@property (copy) NSString* path;
	@end
	@implementation RFClient
	- (instancetype) initWithPath:(NSString *)path { self = [super init]; self.path = path; return self; }
	- (BOOL) isMicroBlogURL { return YES; }
	- (NSString *) userAgentString { return @"Test"; }
	#{method_from('RFClient', 'setupRequest:')}
	- (void) postWithParams:(NSDictionary *)params completion:(void (^)(UUHttpResponse*))handler
	{
		UUHttpRequest* request = [UUHttpRequest new];
		[self setupRequest:request];
		NSCAssert([self.path isEqual:@"/account/verify"] && params[@"token"], @"Verify the token in the form");
		NSCAssert(!request.headerFields[@"Authorization"] && request.headerFields[@"User-Agent"], @"Never send the previous token to verification");
		handler(reply);
	}
	@end

	@interface TestApp : NSObject
	@property (strong) NSWindowController* welcomeController;
	@property (strong) RFTimelineController* timelineController;
	@property BOOL hasPerformedDeferredAccountSetup;
	@property NSUInteger aiSettingsRequestID;
	@end
	@implementation TestApp
	- (TestApp *) prefsController { return self; }
	- (void) setupBookmarks {}
	- (void) setupTimezone {}
	- (void) recordAIRefreshForUsername:(NSString *)username {}
	- (void) showSignInError { errors++; }
	+ (void) rf_showOneButtonAlert:(NSString *)title message:(NSString *)message button:(NSString *)button completionHandler:(id)handler { errors++; }
	#define NSAlert TestApp
	#{method_from('RFAppDelegate', 'showTimelineAfterSignIn')}
	#{method_from('RFAppDelegate', 'verifyAppToken:(NSString *)token showTimelineOnSuccess:')}
	@end

	int main(void)
	{
		@autoreleasepool {
			RFTimelineController* timeline = [RFTimelineController new];
			WebView* view = [WebView new];
			WebFrame* frame = [WebFrame new];
			view.mainFrame = frame;
			timeline.currentWebView = view;
			timeline.signInWebView = view;

			[frame load:@"https://micro.blog/hybrid/signin?token=revoked" status:401];
			[timeline webView:view didCommitLoadForFrame:frame];
			NSCAssert([frame.html containsString:@"https://micro.blog/account/mac"] && ![frame.html containsString:@"revoked"], @"Offer browser sign-in without exposing the token");
			NSCAssert(timeline.completed && !timeline.signInWebView && timeline.shouldSignInForTimeline, @"Finish launch without treating the error as a sign-in");

			[frame load:@"https://micro.blog/hybrid/mentions" status:403];
			[timeline webView:view didCommitLoadForFrame:frame];
			NSCAssert([frame.html containsString:@"Sign In Again"], @"Offer the same recovery for a missing scope");
			frame.html = nil;
			[timeline webView:[WebView new] didCommitLoadForFrame:frame];
			NSCAssert(!frame.html, @"Ignore subframes");
			for (NSString* url in @[ @"https://example.com/hybrid/posts", @"https://micro.blog/other" ]) {
				[frame load:url status:401];
				[timeline webView:view didCommitLoadForFrame:frame];
				NSCAssert(!frame.html, @"Ignore unrelated documents");
			}
			[frame load:@"https://micro.blog/hybrid/posts" status:200];
			[timeline webView:view didCommitLoadForFrame:frame];
			NSCAssert(!frame.html, @"Leave successful pages alone");
			timeline.currentWebView = nil;
			timeline.shouldSignInForTimeline = NO;
			[frame load:@"https://micro.blog/hybrid/posts" status:403];
			[timeline webView:view didCommitLoadForFrame:frame];
			NSCAssert(!timeline.shouldSignInForTimeline, @"A background page cannot reset the current session");
			[frame load:@"https://micro.blog/hybrid/posts" status:500];
			[timeline webView:view didCommitLoadForFrame:frame];
			NSCAssert([frame.html isEqual:@""], @"Keep server errors separate from authentication");

			active = [RFAccount new];
			active.username = @"a";
			timeline.selectedAccount = active;
			timeline.currentWebView = view;
			[frame load:@"https://micro.blog/hybrid/mentions" status:403];
			[timeline webView:view didCommitLoadForFrame:frame];
			tokens = [@{ @"a": @"old", @"b": @"other" } mutableCopy];
			cookies = [NSMutableArray array];
			for (NSString* name in @[ @"rack.session", @"unrelated" ]) {
				[cookies addObject:[NSHTTPCookie cookieWithProperties:@{ NSHTTPCookieName: name, NSHTTPCookieValue: @"test", NSHTTPCookieDomain: @"micro.blog", NSHTTPCookiePath: @"/" }]];
			}
			TestApp* app = [TestApp new];
			app.timelineController = timeline;
			reply = [UUHttpResponse new];
			reply.httpResponse = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://micro.blog/account/verify"] statusCode:200 HTTPVersion:nil headerFields:nil];
			reply.parsedResponse = @{ @"error": @"App token was not valid." };
			[app verifyAppToken:@"old" showTimelineOnSuccess:NO];
			NSCAssert(!errors && !reloads, @"No extra launch alert");
			[app verifyAppToken:@"failed" showTimelineOnSuccess:YES];
			NSCAssert(errors == 1 && [tokens[@"a"] isEqual:@"old"] && !reloads && cookies.count == 2, @"Manual verification failure leaves saved accounts alone");
			reply.parsedResponse = @{ @"username": @"a", @"token": @"new" };
			[app verifyAppToken:@"from-browser" showTimelineOnSuccess:YES];
			NSCAssert([tokens[@"a"] isEqual:@"new"] && [tokens[@"b"] isEqual:@"other"] && reloads == 1, @"Reload the active session with its verified token");
			NSCAssert(timeline.shouldSignInForTimeline && cookies.count == 1 && [[cookies.firstObject name] isEqual:@"unrelated"], @"Reset only the old hybrid session");
			reply.parsedResponse = @{ @"username": @"b" };
			[app verifyAppToken:@"second" showTimelineOnSuccess:YES];
			NSCAssert([tokens[@"b"] isEqual:@"second"] && reloads == 1, @"Adding another account leaves the open timeline alone");
			UUHttpRequest* request = [UUHttpRequest new];
			[[[RFClient alloc] initWithPath:@"/posts/check"] setupRequest:request];
			NSCAssert([request.headerFields[@"Authorization"] isEqual:@"Token new"], @"API requests still authenticate");
			reply.parsedResponse = @{ @"username": @"a", @"token": @"rotated" };
			[app verifyAppToken:@"new" showTimelineOnSuccess:NO];
			NSCAssert([tokens[@"a"] isEqual:@"rotated"] && reloads == 2, @"Retry a pending web sign-in if launch verification replaces the token");
			timeline.currentWebView = nil;
			[app verifyAppToken:@"rotated" showTimelineOnSuccess:YES];
			NSCAssert(reloads == 2, @"Leave native panes alone");
			NSLog(@"Session recovery checks passed.");
		}
		return 0;
	}
OBJC

Dir.mktmpdir('microblog-session-') do |directory|
	path = File.join(directory, 'session.m')
	binary = File.join(directory, 'session')
	File.write(path, source)
	Dir.chdir(ROOT) do
		abort 'Compilation failed' unless system('xcrun', 'clang', '-fobjc-arc', '-framework', 'Cocoa', '-ISource', path, 'Source/RFAccount.m', '-o', binary)
		abort 'Session recovery tests failed' unless system(binary)
	end
end
