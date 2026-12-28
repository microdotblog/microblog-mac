# Run with: ruby Tests/markdown_drop_test.rb
# Exercise the file-opening code without launching the timeline or posting anything.
require 'tmpdir'

delegate = File.read(File.expand_path('../Source/RFAppDelegate.m', __dir__))
methods = [
	/^- \(void\) application:\(NSApplication \*\)application openURLs:.*?^\}/m,
	/^- \(BOOL\) openDocumentAtPath:.*?^\}/m,
	/^- \(void\) showPostWithMarkdown:.*?^\}/m,
	/^- \(void\) showPostWithText:[^\n]* title:.*?^\}/m
].map { |pattern| delegate[pattern] or abort "Missing #{pattern}" }
drain = delegate[/for \(NSString\* markdown in self.pendingMarkdown\).*?self.pendingMarkdown = nil;/m]
abort 'Missing launch handling' unless drain

source = <<~'OBJC'
	#import <Cocoa/Cocoa.h>

	@interface MBBlogImportController : NSWindowController
	- (id) initWithFile:(NSString *)path;
	@end
	@implementation MBBlogImportController
	- (id) initWithFile:(NSString *)path { return [super initWithWindow:nil]; }
	- (void) showWindow:(id)sender {}
	@end

	@interface RFPostController : NSObject
	@property (copy) NSString* initialTitle;
	@property (copy) NSString* initialText;
	@end
	@implementation RFPostController
	- (id) initWithText:(NSString *)text
	{
		self = [super init];
		self.initialText = text;
		return self;
	}
	@end

	@interface TestDelegate : NSObject
	@property (strong) NSMutableArray* pendingMarkdown;
	@property (strong) NSMutableArray* postWindows;
	@property (strong) MBBlogImportController* blogImportController;
	@property (strong) NSURL* otherURL;
	@end
	@implementation TestDelegate
	- (void) handleURLs:(NSArray *)urls { self.otherURL = urls.firstObject; }
	- (void) showPostController:(RFPostController *)post { [self.postWindows addObject:post]; }
	- (void) finishLaunching
	{
		self.postWindows = [NSMutableArray array];
		__DRAIN__
	}
	__METHODS__
	@end

	int main(int argc, const char* argv[])
	{
		@autoreleasepool {
			TestDelegate* app = [TestDelegate new];
			NSURL* file = [NSURL fileURLWithPath:@(argv[1])];
			NSURL* link = [NSURL URLWithString:@"microblog://post?text=test"];
			NSString* text = @"# First & last #\r\n\r\n    Body 🌵\n# Next";
			NSCAssert([text writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"Write test note");
			[app application:nil openURLs:@[file, link]];
			NSCAssert([app.otherURL isEqual:link], @"Preserve non-file URL routing");
			[NSFileManager.defaultManager removeItemAtURL:file error:NULL];
			[app finishLaunching];
			RFPostController* post = app.postWindows.firstObject;
			NSCAssert(app.postWindows.count == 1 && !app.pendingMarkdown, @"Open exactly once on launch");
			NSCAssert([post.initialTitle isEqual:@"First & last"], @"First heading becomes the title");
			NSCAssert([post.initialText isEqual:@"    Body 🌵\n# Next"], @"Keep body formatting");
			text = @"#hashtag\n# Later heading";
			NSCAssert([text writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:NULL], @"Write second note");
			[app application:nil openURLs:@[file]];
			post = app.postWindows.lastObject;
			NSCAssert(app.postWindows.count == 2 && !post.initialTitle.length && [post.initialText isEqual:text], @"Plain text opens unchanged");
			NSCAssert(![app openDocumentAtPath:@"Other.jpg"], @"Skip unrelated files");
			NSCAssert([app openDocumentAtPath:@"Blog.bar"] && app.blogImportController, @"Preserve archive imports");
		}
		return 0;
	}
OBJC

Dir.mktmpdir('microblog-markdown-') do |directory|
	path = File.join(directory, 'drop.m')
	binary = File.join(directory, 'drop')
	File.write(path, source.sub('__METHODS__') { methods.join("\n") }.sub('__DRAIN__') { drain })
	abort 'Compilation failed' unless system('xcrun', 'clang', '-fobjc-arc', '-framework', 'Cocoa', path, '-o', binary)
	abort 'Markdown drop failed' unless system(binary, File.join(directory, 'Note.md'))
	puts 'Markdown drop tests passed.'
end
