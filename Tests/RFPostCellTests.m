#import <Cocoa/Cocoa.h>
#import "RFPost.h"
#import "RFPostCell.h"

// Link RFPost, RFPostCell, NSString+Extras, NSAppearance+Extras, MMMarkdown,
// HTMLParser and HTMLNode with Cocoa and libxml2. No network requests or nib.
@interface RFClient : NSObject
@end
@implementation RFClient
@end

@interface UUHttpSession : NSObject
@end
@implementation UUHttpSession
@end

@interface RFPhoto : NSObject
@property (strong) NSString* publishedURL;
@end
@implementation RFPhoto
@end

int main(void)
{
	@autoreleasepool {
		RFPostCell* cell = [[RFPostCell alloc] initWithFrame:NSMakeRect(0, 0, 500, 120)];
		cell.textField = [NSTextField labelWithString:@""];
		RFPost* post = [[RFPost alloc] init];
		post.title = @"";
		post.postedAt = [NSDate date];
		post.text = @"**Photos**\n\n![First](https://example.com/1.jpg)\n\n"
			@"<img src=\"https://example.com/2.jpg\">\n\n![Third][photo]\n\n"
			@"<video poster=\"https://example.com/4.jpg\"></video>\n\n"
			@"[photo]: https://example.com/3.jpg";
		NSArray* expected = @[ @"https://example.com/1.jpg", @"https://example.com/2.jpg",
			@"https://example.com/3.jpg", @"https://example.com/4.jpg" ];
		[cell setupWithPost:post];
		NSCAssert([[cell.photos valueForKey:@"publishedURL"] isEqual:expected], @"Mixed Markdown, HTML, and video posters");
		NSCAssert([cell.textField.stringValue hasPrefix:@"Photos"], @"Keep the rendered summary");

		[cell setupWithPost:post skipPhotos:NO search:@"Photos"];
		cell.selected = YES;
		NSCAssert([[cell.photos valueForKey:@"publishedURL"] isEqual:expected], @"Search preserves thumbnails");
		NSCAssert([cell.textField.stringValue isEqual:post.displaySummary], @"Selection preserves summary text");
		NSCAssert([cell.textField.attributedStringValue attribute:NSBackgroundColorAttributeName atIndex:0 effectiveRange:NULL], @"Highlight search results");

		[cell setupWithPost:post skipPhotos:YES];
		NSCAssert(!cell.photos.count, @"Skip photos when requested");
		post.text = @"@someone ![New](https://example.com/new.jpg)";
		[cell setupWithPost:post];
		NSCAssert(cell.photos.count == 1 && [[cell.photos.firstObject publishedURL] isEqual:@"https://example.com/new.jpg"], @"Use the edited post");
		post.text = @"[Link](https://example.com/link.jpg) `![Code](https://example.com/code.jpg)` <img alt=\"Missing source\">";
		[cell setupWithPost:post];
		NSCAssert(!cell.photos.count, @"Ignore ordinary links, code and missing image sources");
	}
	return 0;
}
