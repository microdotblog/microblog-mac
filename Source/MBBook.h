//
//  MBBook.h
//  Micro.blog
//
//  Created by Manton Reece on 5/18/22.
//  Copyright © 2022 Micro.blog. All rights reserved.
//

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface MBBook : NSObject

@property (strong) NSNumber* bookID;
@property (strong) NSString* isbn;
@property (strong) NSString* title;
@property (strong) NSString* coverURL;
@property (strong) NSImage* coverImage;
@property (strong) NSArray* authors; // NSString
@property (strong) NSString* bookDescription;
@property (assign) NSInteger pageCount;
@property (strong) NSString* backgroundURL;
@property (strong) NSString* backgroundColor;

- (BOOL) hasSameDetailsAsBook:(MBBook *)book;
- (NSString *) microblogURL;
- (NSString *) pathForCachedCover;
- (NSString *) pathForCachedBackground;
+ (NSString *) pathForCachedImage:(NSString *)filename inFolder:(NSString *)folderName;
- (NSImage *) cachedCover;
- (void) setCachedCover:(NSImage *)image;

@end

NS_ASSUME_NONNULL_END
