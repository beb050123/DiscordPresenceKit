#import "DiscordSDKBridge.h"
#include "cdiscord.h"
#include <string>
#include <dispatch/dispatch.h>

// Discord SDK constants
static const int64_t DISCORD_APP_ID_MIN = 10000000000000000;

// Global state for SDK initialization (SDK uses global callbacks)
static std::atomic<bool> g_sdkInitialized{false};
static std::atomic<bool> g_callbacksCrashed{false};
static std::atomic<bool> g_clientReady{false};
static dispatch_queue_t g_discordQueue = nil;
static const void *kDiscordQueueKey = &kDiscordQueueKey;

/// The one queue every SDK call runs on. The client is created, used and
/// freed there, so an update can never meet a client that shutdown is
/// freeing, and two updates can never be inside the SDK at once.
static dispatch_queue_t DiscordQueue(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        g_discordQueue = dispatch_queue_create("com.discordpresencekit.sdk", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(g_discordQueue, kDiscordQueueKey, (void *)kDiscordQueueKey, NULL);
    });
    return g_discordQueue;
}

/// Runs the block on the SDK queue and waits for it. Safe to call from
/// the queue itself.
static void RunOnDiscordQueue(dispatch_block_t block) {
    dispatch_queue_t queue = DiscordQueue();
    if (dispatch_get_specific(kDiscordQueueKey) != NULL) {
        block();
    } else {
        dispatch_sync(queue, block);
    }
}

@interface DiscordSDKBridge ()
@property (nonatomic, assign) struct Discord_Client *client;
@property (nonatomic, copy) NSString *applicationID;
@property (nonatomic, assign) BOOL isInitialized;
@property (nonatomic, assign) BOOL hasCalledCallbacksSuccessfully;

// Helper to create Discord_String from NSString
+ (Discord_String)discordStringFromString:(NSString *)string;

// Helper to create Discord_String from nil
+ (Discord_String)discordStringFromNil;

@end

@implementation DiscordSDKBridge

- (instancetype)init {
    self = [super init];
    if (self) {
        _client = NULL;
        _isInitialized = NO;
        _hasCalledCallbacksSuccessfully = NO;
        (void)DiscordQueue();
    }
    return self;
}

- (void)dealloc {
    [self shutdown];
}

+ (Discord_String)discordStringFromString:(NSString *)string {
    Discord_String ds;
    if (string == nil) {
        ds.ptr = NULL;
        ds.size = 0;
    } else {
        const char *cstr = [string UTF8String];
        ds.ptr = (uint8_t *)cstr;
        ds.size = strlen(cstr);
    }
    return ds;
}

+ (Discord_String)discordStringFromNil {
    Discord_String ds;
    ds.ptr = NULL;
    ds.size = 0;
    return ds;
}

- (BOOL)initializeWithApplicationID:(NSString *)applicationID
                              error:(NSError **)error {
    __block BOOL succeeded = NO;
    __block NSError *failure = nil;
    RunOnDiscordQueue(^{
        succeeded = [self unlockedInitializeWithApplicationID:applicationID error:&failure];
    });
    if (!succeeded && error) {
        *error = failure;
    }
    return succeeded;
}

- (BOOL)unlockedInitializeWithApplicationID:(NSString *)applicationID
                                      error:(NSError **)error {
    if (_isInitialized) {
        if (error) {
            *error = [NSError errorWithDomain:@"DiscordPresenceKit"
                                        code:1001
                                    userInfo:@{NSLocalizedDescriptionKey: @"SDK already initialized"}];
        }
        return NO;
    }

    // Parse application ID
    int64_t appID = [applicationID longLongValue];
    if (appID < DISCORD_APP_ID_MIN) {
        if (error) {
            *error = [NSError errorWithDomain:@"DiscordPresenceKit"
                                        code:1002
                                    userInfo:@{NSLocalizedDescriptionKey: @"Invalid application ID"}];
        }
        return NO;
    }

    // Initialize SDK globals once
    if (!g_sdkInitialized.exchange(true)) {
        // Set free-threaded mode for safe callback handling
        Discord_SetFreeThreaded();
        Discord_ResetCallbacks();
    }

    // Reset ready state for this client
    g_clientReady.store(false);

    // Create Discord client
    _client = (struct Discord_Client *)malloc(sizeof(Discord_Client));
    if (!_client) {
        if (error) {
            *error = [NSError errorWithDomain:@"DiscordPresenceKit"
                                        code:1003
                                    userInfo:@{NSLocalizedDescriptionKey: @"Failed to allocate client"}];
        }
        return NO;
    }

    // Initialize the client structure
    Discord_Client_Init(_client);

    // Set up status changed callback to track when client is ready
    Discord_Client_SetStatusChangedCallback(_client, 
        [](Discord_Client_Status status, Discord_Client_Error error, int32_t errorDetail, void* userData) {
            if (status == Discord_Client_Status_Ready) {
                g_clientReady.store(true);
            } else if (status == Discord_Client_Status_Disconnected) {
                g_clientReady.store(false);
            }
        }, 
        NULL, NULL);

    // Set application ID
    Discord_Client_SetApplicationId(_client, (uint64_t)appID);

    // Connect to Discord - this can fail silently if Discord isn't running
    Discord_Client_Connect(_client);

    _applicationID = [applicationID copy];
    _isInitialized = YES;

    return YES;
}

- (BOOL)updatePresenceWithDetails:(NSString *)details
                           state:(NSString *)state
                  startTimestamp:(NSNumber *)startTimestamp
                    endTimestamp:(NSNumber *)endTimestamp
                   largeImageKey:(NSString *)largeImageKey
                     largeText:(NSString *)largeText
                   smallImageKey:(NSString *)smallImageKey
                     smallText:(NSString *)smallText
                  button1Label:(NSString *)button1Label
                   button1Url:(NSString *)button1Url
                  button2Label:(NSString *)button2Label
                   button2Url:(NSString *)button2Url
                    activityType:(NSInteger)activityType
                applicationName:(NSString *)applicationName
                         error:(NSError **)error {
    __block BOOL succeeded = NO;
    __block NSError *failure = nil;
    RunOnDiscordQueue(^{
        succeeded = [self unlockedUpdatePresenceWithDetails:details
                                                      state:state
                                             startTimestamp:startTimestamp
                                               endTimestamp:endTimestamp
                                              largeImageKey:largeImageKey
                                                  largeText:largeText
                                              smallImageKey:smallImageKey
                                                  smallText:smallText
                                               button1Label:button1Label
                                                 button1Url:button1Url
                                               button2Label:button2Label
                                                 button2Url:button2Url
                                               activityType:activityType
                                            applicationName:applicationName
                                                      error:&failure];
    });
    if (!succeeded && error) {
        *error = failure;
    }
    return succeeded;
}

- (BOOL)unlockedUpdatePresenceWithDetails:(NSString *)details
                           state:(NSString *)state
                  startTimestamp:(NSNumber *)startTimestamp
                    endTimestamp:(NSNumber *)endTimestamp
                   largeImageKey:(NSString *)largeImageKey
                     largeText:(NSString *)largeText
                   smallImageKey:(NSString *)smallImageKey
                     smallText:(NSString *)smallText
                  button1Label:(NSString *)button1Label
                   button1Url:(NSString *)button1Url
                  button2Label:(NSString *)button2Label
                   button2Url:(NSString *)button2Url
                    activityType:(NSInteger)activityType
                applicationName:(NSString *)applicationName
                         error:(NSError **)error {

    if (!_isInitialized || !_client) {
        if (error) {
            *error = [NSError errorWithDomain:@"DiscordPresenceKit"
                                        code:2001
                                    userInfo:@{NSLocalizedDescriptionKey: @"SDK not initialized"}];
        }
        return NO;
    }

    @try {
        Discord_Activity activity;
        Discord_Activity_Init(&activity);

        // Set details
        if (details != nil) {
            Discord_String ds = [DiscordSDKBridge discordStringFromString:details];
            Discord_Activity_SetDetails(&activity, &ds);
        }

        // Set state
        if (state != nil) {
            Discord_String ds = [DiscordSDKBridge discordStringFromString:state];
            Discord_Activity_SetState(&activity, &ds);
        }

        // Set timestamps
        bool hasTimestamps = false;
        Discord_ActivityTimestamps timestamps;
        Discord_ActivityTimestamps_Init(&timestamps);

        if (startTimestamp != nil) {
            int64_t startSec = [startTimestamp longLongValue];
            Discord_ActivityTimestamps_SetStart(&timestamps, startSec * 1000); // Convert to milliseconds
            hasTimestamps = true;
        } else if (endTimestamp != nil) {
            int64_t endSec = [endTimestamp longLongValue];
            Discord_ActivityTimestamps_SetEnd(&timestamps, endSec * 1000); // Convert to milliseconds
            hasTimestamps = true;
        }

        if (hasTimestamps) {
            Discord_Activity_SetTimestamps(&activity, &timestamps);
        }

        Discord_ActivityTimestamps_Drop(&timestamps);

        // Set assets
        bool hasAssets = (largeImageKey != nil || smallImageKey != nil);
        Discord_ActivityAssets assets;
        Discord_ActivityAssets_Init(&assets);

        if (largeImageKey != nil) {
            Discord_String ds = [DiscordSDKBridge discordStringFromString:largeImageKey];
            Discord_ActivityAssets_SetLargeImage(&assets, &ds);
            if (largeText != nil) {
                Discord_String textDs = [DiscordSDKBridge discordStringFromString:largeText];
                Discord_ActivityAssets_SetLargeText(&assets, &textDs);
            }
        }

        if (smallImageKey != nil) {
            Discord_String ds = [DiscordSDKBridge discordStringFromString:smallImageKey];
            Discord_ActivityAssets_SetSmallImage(&assets, &ds);
            if (smallText != nil) {
                Discord_String textDs = [DiscordSDKBridge discordStringFromString:smallText];
                Discord_ActivityAssets_SetSmallText(&assets, &textDs);
            }
        }

        if (hasAssets) {
            Discord_Activity_SetAssets(&activity, &assets);
        }

        Discord_ActivityAssets_Drop(&assets);

        // Set buttons (max 2)
        if (button1Label != nil && button1Url != nil) {
            Discord_ActivityButton button;
            Discord_ActivityButton_Init(&button);

            Discord_String labelDs = [DiscordSDKBridge discordStringFromString:button1Label];
            Discord_ActivityButton_SetLabel(&button, labelDs);

            Discord_String urlDs = [DiscordSDKBridge discordStringFromString:button1Url];
            Discord_ActivityButton_SetUrl(&button, urlDs);

            Discord_Activity_AddButton(&activity, &button);
            Discord_ActivityButton_Drop(&button);
        }

        if (button2Label != nil && button2Url != nil) {
            Discord_ActivityButton button;
            Discord_ActivityButton_Init(&button);

            Discord_String labelDs = [DiscordSDKBridge discordStringFromString:button2Label];
            Discord_ActivityButton_SetLabel(&button, labelDs);

            Discord_String urlDs = [DiscordSDKBridge discordStringFromString:button2Url];
            Discord_ActivityButton_SetUrl(&button, urlDs);

            Discord_Activity_AddButton(&activity, &button);
            Discord_ActivityButton_Drop(&button);
        }

        // Set activity type
        Discord_Activity_SetType(&activity, (enum Discord_ActivityTypes)activityType);

        // Set application name override
        if (applicationName != nil) {
            Discord_String nameDs = [DiscordSDKBridge discordStringFromString:applicationName];
            Discord_Activity_SetName(&activity, nameDs);
        }

        // Update presence with a valid callback (required when using free-threaded mode)
        Discord_Client_UpdateRichPresence(_client, &activity, 
            [](Discord_ClientResult* result, void* userData) {
                // Callback for presence update - we don't need to do anything
                // but the SDK requires a valid callback in free-threaded mode
                if (result && !Discord_ClientResult_Successful(result)) {
                    Discord_String errorStr;
                    Discord_ClientResult_Error(result, &errorStr);
                    NSLog(@"DiscordSDK: Presence update failed");
                    Discord_ClientResult_Drop(result);
                }
            }, 
            NULL, NULL);

        Discord_Activity_Drop(&activity);

        return YES;

    } @catch (NSException *exception) {
        if (error) {
            *error = [NSError errorWithDomain:@"DiscordPresenceKit"
                                        code:2002
                                    userInfo:@{NSLocalizedDescriptionKey: exception.reason ?: @"Unknown error"}];
        }
        return NO;
    }
}

- (void)runCallbacks {
    RunOnDiscordQueue(^{
        // Don't call if we know it crashes
        if (g_callbacksCrashed.load()) {
            return;
        }

        // Skip if not initialized
        if (!self->_isInitialized || self->_client == NULL) {
            return;
        }

        // The SDK can crash if RunCallbacks is called before the client
        // is connected, so wait until it is.
        if (!g_clientReady.load() && !self->_hasCalledCallbacksSuccessfully) {
            enum Discord_Client_Status status = Discord_Client_GetStatus(self->_client);
            if (status != Discord_Client_Status_Connected &&
                status != Discord_Client_Status_Ready) {
                return;
            }
        }

        @try {
            Discord_RunCallbacks();
            self->_hasCalledCallbacksSuccessfully = YES;
        } @catch (NSException *exception) {
            // Mark as crashed to prevent future calls
            g_callbacksCrashed.store(true);
            NSLog(@"DiscordSDK: RunCallbacks crashed: %@", exception.reason);
        }
    });
}

- (void)shutdown {
    // dealloc ends here too, where self must not be retained by a block.
    __unsafe_unretained DiscordSDKBridge *unretainedSelf = self;
    RunOnDiscordQueue(^{
        DiscordSDKBridge *bridge = unretainedSelf;
        if (bridge->_client != NULL) {
            Discord_Client_Disconnect(bridge->_client);
            Discord_Client_Drop(bridge->_client);
            free(bridge->_client);
            bridge->_client = NULL;
        }
        bridge->_isInitialized = NO;
        bridge->_hasCalledCallbacksSuccessfully = NO;
        g_clientReady.store(false);
    });
}

@end
