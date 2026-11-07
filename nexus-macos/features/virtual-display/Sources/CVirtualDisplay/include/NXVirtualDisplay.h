#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// A monitor that exists only in software, made with the private CGVirtualDisplay classes in
/// CoreGraphics (the same ones DeskPad uses). The monitor is removed when this object is released.
@interface NXVirtualDisplay : NSObject

/// False when this macOS does not have the private classes.
+ (BOOL)isAvailable;

/// `modes` holds width, height pairs in pixels. Every mode runs at `refreshRate`.
/// With `hiDPI` a mode half as large is drawn at 2x.
- (nullable instancetype)initWithName:(NSString *)name
                            maxWidth:(NSUInteger)maxWidth
                           maxHeight:(NSUInteger)maxHeight
                   sizeInMillimeters:(CGSize)size
                               modes:(NSArray<NSValue *> *)modes
                         refreshRate:(double)refreshRate
                               hiDPI:(BOOL)hiDPI;

@property (nonatomic, readonly) CGDirectDisplayID displayID;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
