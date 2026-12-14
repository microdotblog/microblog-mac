# Run with: ruby Tests/video_upload_lifecycle_test.rb
# Exercise the post composer's production video callbacks without sending a post.
require 'tmpdir'

root = File.expand_path('..', __dir__)
posts = File.read(File.join(root, 'Source/RFPostController.m'))
methods = %w[uploadVideoPhoto handleVideoUploadFailureWithMessage pollForProcessedVideo].map do |name|
	posts[/^- \(void\) #{name}:.*?^\}/m] or abort "Missing #{name}"
end.join("\n")

source = <<~OBJC
	#import <Foundation/Foundation.h>
	#define RFDispatchMainAsync(block) block()
	#define RFDispatchSeconds(delay, block) block()
	static const NSInteger kVideoProcessingMaxAttempts = 3;
	static NSString* alert_message;
	static NSArray* responses;
	static NSUInteger polls;

	@interface NSAlert : NSObject
	@end
	@implementation NSAlert
	+ (void) rf_showOneButtonAlert:(NSString *)title message:(NSString *)message button:(NSString *)button completionHandler:(void (^)(void))handler
	{
		alert_message = message;
	}
	@end
	@interface NSError (Network)
	- (NSString *) mb_networkMessageWithResponse:(NSHTTPURLResponse *)response;
	@end
	@interface RFPhoto : NSObject
	@property (strong) NSURLRequest* videoAsset;
	@property (copy) NSString* tempVideoPath;
	@property (copy) NSString* publishedURL;
	@end
	@implementation RFPhoto
	- (void) removeTemporaryVideo { self.tempVideoPath = nil; }
	@end
	@interface MBUploadProgress : NSObject
	@property (copy) NSString* currentFileID;
	@end
	@implementation MBUploadProgress
	- (void) uploadFileInBackground:(NSString *)path completion:(void (^)(CGFloat, NSError *))handler
	{
		self.currentFileID = @"123456";
		handler(1.0, nil);
	}
	- (void) uploadFinished:(void (^)(BOOL))handler
	{
		self.currentFileID = nil;
		handler(YES);
	}
	@end
	@interface UUHttpResponse : NSObject
	@property (strong) NSError* httpError;
	@property (strong) NSHTTPURLResponse* httpResponse;
	@property (strong) id parsedResponse;
	@end
	@implementation UUHttpResponse
	@end
	@interface RFClient : NSObject
	@end
	@implementation RFClient
	- (instancetype) initWithPath:(NSString *)path
	{
		NSCAssert([path isEqualToString:@"/micropub/media"], @"Do not poll account-wide status");
		return [super init];
	}
	- (void) getWithQueryArguments:(NSDictionary *)args completion:(void (^)(UUHttpResponse *))handler
	{
		NSCAssert([args[@"q"] isEqual:@"status"] && [args[@"file_id"] isEqual:@"123456"], @"Only ask for this upload");
		UUHttpResponse* response = [UUHttpResponse new];
		response.httpResponse = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://micro.blog/micropub/media"] statusCode:200 HTTPVersion:nil headerFields:nil];
		response.parsedResponse = responses[polls++];
		handler(response);
	}
	@end
	@interface TestComposer : NSObject
	@property (strong) MBUploadProgress* videoUploader;
	@property BOOL progressHidden;
	@end
	@implementation TestComposer
	- (void) hideProgressHeader { self.progressHidden = YES; }
	#{methods}
	@end

	int main(void)
	{
		@autoreleasepool {
			TestComposer* composer = [TestComposer new];
			RFPhoto* photo = [RFPhoto new];
			photo.tempVideoPath = @"video.mov";
			NSString* old_url = @"https://example.com/previous/playlist.m3u8";
			NSString* new_url = @"https://example.com/current/playlist.m3u8";
			NSString* limit = @"This video is 62 seconds long. Your plan allows videos up to 60 seconds.";
			NSDictionary* pending = @{ @"is_processing": @YES, @"url": old_url };
			__block NSInteger completions = 0;
			void (^sent)(void) = ^{ completions++; };

			for (NSDictionary* failure in @[
				@{ @"is_processing": @NO, @"url": [NSNull null] },
				@{ @"url": old_url },
				@{ @"is_processing": @NO, @"url": old_url, @"error": @"video_processing_failed", @"error_description": limit }
			]) {
				polls = 0;
				alert_message = nil;
				composer.progressHidden = NO;
				responses = @[ pending, failure ];
				[composer uploadVideoPhoto:photo completion:sent];
				NSCAssert(polls == 2 && completions == 0 && !photo.publishedURL, @"Do not publish a failed or indeterminate upload");
				NSCAssert(alert_message.length && composer.progressHidden && photo.tempVideoPath, @"Report failure and retain the file for retry");
			}
			NSCAssert([alert_message isEqual:limit], @"Show the server's plan limit");

			polls = 0;
			responses = @[ pending, pending, pending ];
			[composer uploadVideoPhoto:photo completion:sent];
			NSCAssert(polls == 3 && !photo.publishedURL && completions == 0, @"Timeout never publishes an old video");

			polls = 0;
			alert_message = nil;
			responses = @[ pending, @{ @"is_processing": @NO, @"url": new_url } ];
			[composer uploadVideoPhoto:photo completion:sent];
			NSCAssert(completions == 1 && [photo.publishedURL isEqual:new_url], @"Retry attaches only the successful upload");
			NSCAssert(!alert_message && !photo.tempVideoPath, @"Clean up once the video is attached");
			NSLog(@"Video upload lifecycle tests passed.");
		}
		return 0;
	}
OBJC

Dir.mktmpdir('microblog-video-tests-') do |directory|
	path = File.join(directory, 'video.m')
	binary = File.join(directory, 'video')
	File.write(path, source)
	abort 'Compilation failed' unless system('xcrun', 'clang', '-fobjc-arc', '-framework', 'Foundation', path, '-o', binary)
	abort 'Lifecycle tests failed' unless system(binary)
end
