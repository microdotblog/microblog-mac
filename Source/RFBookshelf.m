//
//  RFBookshelf.m
//  Micro.blog
//
//  Created by Manton Reece on 5/18/22.
//  Copyright © 2022 Micro.blog. All rights reserved.
//

#import "RFBookshelf.h"

@implementation RFBookshelf

- (BOOL) isEqualToBookshelf:(RFBookshelf *)bookshelf
{
	return [self.bookshelfID isEqualToNumber:bookshelf.bookshelfID];
}

- (BOOL) isLibrary;
{
	return [self.type isEqualToString:@"loans"] || [self.type isEqualToString:@"holds"];
}

@end
