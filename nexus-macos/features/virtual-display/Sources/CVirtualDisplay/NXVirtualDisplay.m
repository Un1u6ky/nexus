#import "NXVirtualDisplay.h"

// Private CoreGraphics classes. They are looked up by name at run time, so a macOS without them
// returns nil instead of failing to launch.
@class CGVirtualDisplay;

@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nonatomic) dispatch_queue_t queue;
@property (retain, nonatomic) NSString *name;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int vendorID;
@property (copy, nonatomic) void (^terminationHandler)(id, CGVirtualDisplay *);
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (retain, nonatomic) NSArray<CGVirtualDisplayMode *> *modes;
@property (nonatomic) unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property (readonly, nonatomic) CGDirectDisplayID displayID;
@end

@implementation NXVirtualDisplay {
    id _display;
}

+ (BOOL)isAvailable {
    return NSClassFromString(@"CGVirtualDisplay") != nil
        && NSClassFromString(@"CGVirtualDisplayDescriptor") != nil
        && NSClassFromString(@"CGVirtualDisplaySettings") != nil
        && NSClassFromString(@"CGVirtualDisplayMode") != nil;
}

- (nullable instancetype)initWithName:(NSString *)name
                            maxWidth:(NSUInteger)maxWidth
                           maxHeight:(NSUInteger)maxHeight
                   sizeInMillimeters:(CGSize)size
                               modes:(NSArray<NSValue *> *)modes
                         refreshRate:(double)refreshRate
                               hiDPI:(BOOL)hiDPI {
    if (![NXVirtualDisplay isAvailable] || modes.count == 0) {
        return nil;
    }
    self = [super init];
    if (!self) {
        return nil;
    }
    CGVirtualDisplayDescriptor *descriptor = [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    descriptor.queue = dispatch_get_main_queue();
    descriptor.name = name;
    descriptor.maxPixelsWide = (unsigned int)maxWidth;
    descriptor.maxPixelsHigh = (unsigned int)maxHeight;
    descriptor.sizeInMillimeters = size;
    descriptor.vendorID = 0x4E58; // "NX"
    descriptor.productID = 0x5644; // "VD"
    // macOS knows a display by vendor, product, and serial, and keeps a ColorSync profile and an arrangement
    // for each one it saw. A fixed serial makes every Nexus Display the same monitor to macOS, so showing it
    // again does not add one more "Nexus Display" profile to Displays settings.
    descriptor.serialNum = 0x4E584431; // "NXD1"
    descriptor.terminationHandler = ^(id sender, CGVirtualDisplay *display) {};

    CGVirtualDisplay *display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
    if (display == nil || display.displayID == 0) {
        return nil;
    }
    NSMutableArray<CGVirtualDisplayMode *> *list = [NSMutableArray arrayWithCapacity:modes.count];
    for (NSValue *value in modes) {
        CGSize mode = value.sizeValue;
        CGVirtualDisplayMode *entry = [[NSClassFromString(@"CGVirtualDisplayMode") alloc]
            initWithWidth:(NSUInteger)mode.width height:(NSUInteger)mode.height refreshRate:refreshRate];
        if (entry != nil) {
            [list addObject:entry];
        }
    }
    CGVirtualDisplaySettings *settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
    settings.hiDPI = hiDPI ? 1 : 0;
    settings.modes = list;
    if (![display applySettings:settings]) {
        return nil;
    }
    _display = display;
    _displayID = display.displayID;
    return self;
}

@end
