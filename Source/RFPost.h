//
//  RFPost.h
//  Snippets
//
//  Created by Manton Reece on 3/24/19.
//  Copyright © 2019 Riverfold Software. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface RFPost : NSObject

@property (strong) NSNumber* postID;
@property (strong) NSString* title;
@property (strong) NSString* text;
@property (strong) NSString* summary;
@property (strong) NSString* url;
@property (strong) NSDate* postedAt;
@property (assign) BOOL isDraft;
@property (assign) BOOL isReply;
@property (strong) NSString* channel;
@property (strong) NSArray* categories;
@property (strong) NSArray* syndication; // UIDs like "bluesky"

- (id) initFromProperties:(NSDictionary *)props;

- (NSString *) displayHTML;
+ (NSString *) displaySummaryForHTML:(NSString *)html;
- (NSString *) displaySummary;
- (BOOL) isPage;

- (void) fetchTimelineItemIDWithCompletion:(void (^)(NSString* _Nullable itemID, NSString* _Nullable errorMessage))handler;

@end

NS_ASSUME_NONNULL_END
