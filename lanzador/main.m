// Meta Ads Analyst para macOS: lanzador de la app.
//
// Es el ejecutable de «Meta Ads Analyst.app» (Contents/MacOS/MetaAdsAnalyst). Hace en el Mac lo mismo que
// «Meta Ads Analyst.exe» en Windows:
//
//   1. La primera vez (y tras cada actualización) instala el programa que viene dentro de la app
//      (Contents/Resources/programa.tar.gz y python-<arquitectura>.tar.gz) en
//      ~/Library/Application Support/Meta Ads Analyst (programa)/<versión>, con una ventana de progreso.
//   2. Abre el servidor local (con el Python incluido) y el servidor abre la ventana del programa en el navegador.
//   3. Sigue en el Dock mientras el programa está abierto: al pulsar su icono se vuelve a abrir la ventana, y al
//      salir (⌘Q o «Salir» en el Dock) se cierra el servidor. Si la app termina de golpe, el servidor lo detecta y
//      se cierra solo (python -m app --exit-with-parent).
//
// Por qué se instala fuera de la app: macOS puede ejecutar una app recién descargada desde una ubicación aleatoria
// de solo lectura (App Translocation) y marca todos sus archivos como descargados de internet (cuarentena), lo que
// haría que el sistema pidiera permiso por cada biblioteca de Python. Copiado fuera y sin esa marca, el programa se
// ejecuta igual esté donde esté la app. Los datos del usuario están en otra carpeta y no se tocan nunca.
//
// Se compila en un Mac (o en GitHub Actions) con lanzador/compilar.sh: binario universal (Apple Silicon e Intel)
// para macOS 11 o posterior.

#import <Cocoa/Cocoa.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <fts.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/file.h>
#include <sys/mount.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <sys/xattr.h>
#include <unistd.h>

static NSString *const kAppName = @"Meta Ads Analyst";
static NSString *const kProgramsFolder = @"Meta Ads Analyst (programa)";
static const int kStartAttempts = 480;   // x 0,25 s = 2 minutos como máximo para arrancar
static const int kStopAttempts = 60;     // x 0,25 s = 15 s para cerrarse ordenadamente

// --------------------------------------------------------------------------------------------------- utilidades

static NSString *EnvOr(NSString *name, NSString *fallback) {
    NSString *value = NSProcessInfo.processInfo.environment[name];
    return value.length ? value : fallback;
}

static NSString *ApplicationSupport(void) {
    NSArray<NSString *> *dirs =
        NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    return dirs.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
}

static NSString *Trimmed(NSString *text) {
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// Apple Silicon (también si este proceso se ejecutara con Rosetta).
static BOOL IsAppleSilicon(void) {
    int value = 0;
    size_t size = sizeof(value);
    if (sysctlbyname("hw.optional.arm64", &value, &size, NULL, 0) != 0) return NO;
    return value == 1;
}

static int ServerPort(void) {
    int port = EnvOr(@"MAA_PORT", @"8765").intValue;
    return (port > 0 && port < 65536) ? port : 8765;
}

// Conexión TCP a 127.0.0.1:<puerto> con tiempos máximos de 2 s; -1 si nadie escucha.
static int ConnectLocal(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct timeval timeout = {2, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_len = sizeof(addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

// YES si algún programa escucha en el puerto, en 127.0.0.1 o en ::1 («localhost» en macOS es primero ::1).
static BOOL PortAnswers(int port) {
    int fd = ConnectLocal(port);
    if (fd >= 0) {
        close(fd);
        return YES;
    }
    fd = socket(AF_INET6, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    struct timeval timeout = {2, 0};
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    struct sockaddr_in6 addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin6_len = sizeof(addr);
    addr.sin6_family = AF_INET6;
    addr.sin6_port = htons((uint16_t)port);
    addr.sin6_addr = in6addr_loopback;
    BOOL answers = connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0;
    close(fd);
    return answers;
}

// Pregunta al servidor local por /api/health. YES si responde Meta Ads Analyst de esta cuenta de usuario (el de
// otra cuenta del Mac no se reutiliza: se verían sus datos; las versiones sin «owner» se dan por propias).
static BOOL ServerIsOurs(int port) {
    int fd = ConnectLocal(port);
    if (fd < 0) return NO;
    BOOL ours = NO;
    {
        char request[128];
        int length = snprintf(request, sizeof(request), "GET /api/health HTTP/1.0\r\nHost: 127.0.0.1:%d\r\n\r\n", port);
        if (length > 0 && send(fd, request, (size_t)length, 0) == length) {
            char reply[4096];
            size_t total = 0;
            ssize_t got;
            while (total < sizeof(reply) - 1 && (got = recv(fd, reply + total, sizeof(reply) - 1 - total, 0)) > 0) {
                total += (size_t)got;
            }
            reply[total] = '\0';
            char owner[48];
            snprintf(owner, sizeof(owner), "\"owner\":\"uid-%d\"", (int)getuid());
            ours = strstr(reply, " 200 ") != NULL && strstr(reply, "\"Meta Ads Analyst\"") != NULL &&
                   (strstr(reply, "\"owner\":") == NULL || strstr(reply, owner) != NULL);
        }
    }
    close(fd);
    return ours;
}

// Quita la marca de «descargado de internet» de todo lo instalado (lo creó este programa, no un navegador).
static void RemoveQuarantine(NSString *root) {
    char *paths[] = {(char *)root.fileSystemRepresentation, NULL};
    FTS *walk = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    if (walk == NULL) return;
    FTSENT *entry;
    while ((entry = fts_read(walk)) != NULL) {
        if (entry->fts_info == FTS_DP) continue;  // directorio ya visitado (recorrido en postorden)
        removexattr(entry->fts_path, "com.apple.quarantine", XATTR_NOFOLLOW);
    }
    fts_close(walk);
}

// Abre un archivo para añadir al final (O_APPEND): el lanzador y Python escriben en el mismo registro sin pisarse.
static NSFileHandle *AppendTo(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0644);
    return fd < 0 ? nil : [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
}

// Ejecuta una herramienta del sistema y espera a que termine. Devuelve YES si salió con código 0.
static BOOL RunTool(NSString *path, NSArray<NSString *> *arguments, NSString **output) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:path];
    task.arguments = arguments;
    task.standardInput = [NSFileHandle fileHandleWithNullDevice];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = pipe;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) {
        if (output) *output = error.localizedDescription ?: @"";
        return NO;
    }
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (output) *output = Trimmed([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"");
    return task.terminationStatus == 0;
}

// --------------------------------------------------------------------------------------------------- instalación

static NSString *InstalledBuild(NSString *dir) {
    NSString *text = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"instalado.txt"]
                                               encoding:NSUTF8StringEncoding
                                                  error:nil];
    return text ? Trimmed(text) : nil;
}

// La instalación es de esta compilación y no le falta nada esencial (por ejemplo, si un limpiador borró archivos).
static BOOL InstallLooksComplete(NSString *dir, NSString *build) {
    if (![InstalledBuild(dir) isEqualToString:build]) return NO;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *part in @[ @"arrancar.py", @"backend/app/__main__.py", @"backend/app/main.py",
                              @"frontend/dist/index.html", @"python/lib/python3.13/os.py" ]) {
        if (![fm fileExistsAtPath:[dir stringByAppendingPathComponent:part]]) return NO;
    }
    return [fm isExecutableFileAtPath:[dir stringByAppendingPathComponent:@"python/bin/python3.13"]];
}

// Bloqueo entre procesos: dos lanzadores a la vez nunca instalan ni borran versiones al mismo tiempo.
static int LockPrograms(NSString *root) {
    NSString *path = [root stringByAppendingPathComponent:@".instalar.lock"];
    int fd = open(path.fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC, 0644);
    if (fd >= 0) flock(fd, LOCK_EX);
    return fd;
}

static void UnlockPrograms(int fd) {
    if (fd < 0) return;
    flock(fd, LOCK_UN);
    close(fd);
}

// Descomprime el programa en una carpeta temporal y la renombra al final: si algo falla (o se apaga el Mac a
// mitad), nunca queda una instalación a medias con la marca de completa.
static const long long kInstallBytes = 150LL * 1000 * 1000;  // programa + Python instalados ocupan unos 100 MB
static NSString *const kNoSpace = @"No queda espacio libre suficiente en el disco para instalar Meta Ads Analyst "
                                  @"(hacen falta unos 150 MB). Libera espacio y vuelve a abrir la app.";

// Espacio libre del disco donde está `path` (incluido el que macOS puede liberar solo); -1 si no se sabe.
static long long FreeBytes(NSString *path) {
    NSNumber *capacity = nil;
    [[NSURL fileURLWithPath:path] getResourceValue:&capacity forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    if (capacity.longLongValue > 0) return capacity.longLongValue;
    struct statfs fs;
    if (statfs(path.fileSystemRepresentation, &fs) == 0) return (long long)fs.f_bavail * (long long)fs.f_bsize;
    return -1;
}

static BOOL Install(NSString *resources, NSString *root, NSString *version, NSString *build, NSString **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = [root stringByAppendingPathComponent:version];
    NSString *tmp = [root stringByAppendingPathComponent:
                              [NSString stringWithFormat:@".%@.instalando-%d", version, (int)getpid()]];
    NSString *arch = IsAppleSilicon() ? @"arm64" : @"x86_64";
    NSArray<NSString *> *parts = @[ @"programa.tar.gz", [NSString stringWithFormat:@"python-%@.tar.gz", arch] ];
    for (NSString *part in parts) {
        if (![fm fileExistsAtPath:[resources stringByAppendingPathComponent:part]]) {
            *error = [NSString stringWithFormat:@"Falta %@ dentro de la app. Vuelve a descomprimir el zip original.", part];
            return NO;
        }
    }
    [fm removeItemAtPath:tmp error:nil];
    long long available = FreeBytes(root);
    if (available >= 0 && available < kInstallBytes) {
        *error = kNoSpace;
        return NO;
    }
    NSError *fsError = nil;
    if (![fm createDirectoryAtPath:tmp withIntermediateDirectories:YES attributes:nil error:&fsError]) {
        *error = [NSString stringWithFormat:@"No se pudo crear %@: %@", tmp, fsError.localizedDescription];
        return NO;
    }
    for (NSString *part in parts) {
        NSString *output = nil;
        NSString *archive = [resources stringByAppendingPathComponent:part];
        if (!RunTool(@"/usr/bin/tar", @[ @"-xzf", archive, @"-C", tmp ], &output)) {
            *error = [output rangeOfString:@"No space left"].location != NSNotFound
                         ? kNoSpace
                         : [NSString stringWithFormat:@"No se pudo descomprimir %@: %@", part, output];
            [fm removeItemAtPath:tmp error:nil];
            return NO;
        }
    }
    RemoveQuarantine(tmp);
    NSString *marker = [build stringByAppendingString:@"\n"];
    if (![marker writeToFile:[tmp stringByAppendingPathComponent:@"instalado.txt"]
                  atomically:YES
                    encoding:NSUTF8StringEncoding
                       error:&fsError]) {
        *error = [NSString stringWithFormat:@"No se pudo escribir en %@: %@", tmp, fsError.localizedDescription];
        [fm removeItemAtPath:tmp error:nil];
        return NO;
    }
    if ([fm fileExistsAtPath:dir]) {  // instalación incompleta o de otra compilación de la misma versión
        NSString *old = [root stringByAppendingPathComponent:
                                  [NSString stringWithFormat:@".%@.viejo-%d", version, (int)getpid()]];
        if (![fm moveItemAtPath:dir toPath:old error:&fsError]) {
            *error = [NSString stringWithFormat:@"No se pudo sustituir %@: %@", dir, fsError.localizedDescription];
            [fm removeItemAtPath:tmp error:nil];
            return NO;
        }
        [fm removeItemAtPath:old error:nil];
    }
    if (![fm moveItemAtPath:tmp toPath:dir error:&fsError]) {
        *error = [NSString stringWithFormat:@"No se pudo completar la instalación en %@: %@", dir,
                                            fsError.localizedDescription];
        [fm removeItemAtPath:tmp error:nil];
        return NO;
    }
    return YES;
}

// Borra las versiones anteriores (y restos de instalaciones interrumpidas). Se llama con el servidor de esta
// versión ya en marcha: ninguna otra versión puede estar abierta (usaría el mismo puerto).
static void RemoveOtherVersions(NSString *root, NSString *version) {
    NSFileManager *fm = NSFileManager.defaultManager;
    int lock = LockPrograms(root);
    for (NSString *name in [fm contentsOfDirectoryAtPath:root error:nil]) {
        if ([name isEqualToString:version] || [name isEqualToString:@".instalar.lock"]) continue;
        [fm removeItemAtPath:[root stringByAppendingPathComponent:name] error:nil];
    }
    UnlockPrograms(lock);
}

// Proceso del servidor mientras está abierto (0 si no): lo leen los seguros de salida desde otros hilos.
static _Atomic pid_t gServerPid = 0;

// Cierra a la fuerza el servidor (si sigue siendo un proceso hijo sin recoger: nunca otro proceso con el mismo
// número) y la app. Solo para cuando el hilo principal no responde.
static void ExitNow(int code) {
    pid_t server = atomic_load(&gServerPid);
    if (server > 0 && waitpid(server, NULL, WNOHANG) == 0) kill(server, SIGKILL);
    _exit(code);
}

// Último recurso al salir: si la app no ha terminado de cerrarse en unos segundos (25 con el servidor abierto, que
// tiene 15 para cerrarse ordenadamente; 5 sin él), se cierra a la fuerza. Se programa en otro hilo: funciona aunque
// el principal esté bloqueado (en un Mac con Intel se vio bloqueado por un servicio del sistema).
static void ExitSoon(void) {
    static atomic_int armed = 0;
    if (atomic_exchange(&armed, 1)) return;
    double seconds = atomic_load(&gServerPid) > 0 ? 25 : 5;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                       ExitNow(0);
                   });
}

// La señal se atiende en el bucle principal (dispatch_source). Con un manejador propio (y no SIG_IGN), los
// procesos que abre la app recuperan el comportamiento normal de la señal.
static void IgnoreSignal(int signo) {}

// --------------------------------------------------------------------------------------------------- la app

@interface AppDelegate : NSObject <NSApplicationDelegate>
@end

@implementation AppDelegate {
    NSString *_resources;
    NSString *_version;
    NSString *_build;
    NSString *_programs;
    NSString *_programDir;
    NSString *_dataDir;
    NSString *_logPath;
    NSTask *_server;
    NSMutableSet<NSTask *> *_helpers;  // procesos que abren ventanas (se guardan hasta que terminan)
    NSWindow *_progress;
    id<NSObject> _activity;
    dispatch_source_t _sigterm;
    int _port;
    BOOL _ready;
    BOOL _quitting;
    BOOL _failed;
    BOOL _installed;  // en este arranque ya se instaló o reparó el programa
    int _starts;      // arranques del servidor en esta sesión (el registro se vacía solo en el primero)
}

- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    [self buildMenu];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSFileManager *fm = NSFileManager.defaultManager;
    // Una petición de cierre con SIGTERM (kill, launchd) se trata como ⌘Q: también se cierra el servidor.
    signal(SIGTERM, IgnoreSignal);
    // La señal se recibe en otro hilo: así el seguro de salida se activa aunque el principal esté bloqueado.
    _sigterm = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0,
                                      dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    __weak AppDelegate *weakSigterm = self;
    dispatch_source_set_event_handler(_sigterm, ^{
        ExitSoon();
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSigterm quit];
        });
    });
    dispatch_resume(_sigterm);
    _port = ServerPort();
    _resources = NSBundle.mainBundle.resourcePath;
    NSString *support = ApplicationSupport();
    _dataDir = EnvOr(@"MAA_DATA_DIR", [support stringByAppendingPathComponent:kAppName]);
    _programs = EnvOr(@"MAA_PROGRAM_DIR", [support stringByAppendingPathComponent:kProgramsFolder]);
    [fm createDirectoryAtPath:_dataDir withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:_programs withIntermediateDirectories:YES attributes:nil error:nil];
    _logPath = [_dataDir stringByAppendingPathComponent:@"lanzador.log"];
    // Sin App Nap: el servidor tiene que responder enseguida aunque la app no tenga ventanas propias.
    _activity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                                                             reason:@"Servidor local de Meta Ads Analyst"];

    NSString *versionText = [NSString stringWithContentsOfFile:[_resources stringByAppendingPathComponent:@"version.txt"]
                                                      encoding:NSUTF8StringEncoding
                                                         error:nil];
    _build = Trimmed(versionText ?: @"");
    _version = [_build componentsSeparatedByString:@" "].firstObject;
    NSCharacterSet *invalid =
        [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-_"]
            .invertedSet;
    if (!_version.length || [_version rangeOfCharacterFromSet:invalid].location != NSNotFound) {
        [self fail:@"El paquete de Meta Ads Analyst está incompleto"
            detail:@"Falta la información de la versión dentro de la app. Vuelve a descomprimir el zip original."];
        return;
    }
    _programDir = [_programs stringByAppendingPathComponent:_version];
    if (InstallLooksComplete(_programDir, _build)) {
        [self startServer];
        return;
    }
    [self installThenStart];
}

// Instala (o repara) el programa en segundo plano, con la ventana de progreso, y después arranca el servidor.
- (void)installThenStart {
    _installed = YES;  // si aun así no arranca, reinstalar otra vez no serviría
    [self showProgress];
    NSString *resources = _resources, *programs = _programs, *programDir = _programDir;
    NSString *version = _version, *build = _build;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *error = nil;
        int lock = LockPrograms(programs);
        BOOL ok = InstallLooksComplete(programDir, build) ||  // otro lanzador acaba de instalarla
                  Install(resources, programs, version, build, &error);
        UnlockPrograms(lock);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideProgress];
            if (ok) {
                [self startServer];
            } else {
                [self fail:@"No se pudo preparar Meta Ads Analyst" detail:error];
            }
        });
    });
}

- (NSString *)python {
    return [_programDir stringByAppendingPathComponent:@"python/bin/python3"];
}

- (NSTask *)pythonTaskWithArguments:(NSArray<NSString *> *)extra output:(NSFileHandle *)output {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:[self python]];
    // -I: Python aislado (no lee variables PYTHON* ni carpetas del usuario); -X utf8: textos siempre en UTF-8.
    NSMutableArray<NSString *> *arguments =
        [@[ @"-I", @"-X", @"utf8", [_programDir stringByAppendingPathComponent:@"arrancar.py"] ] mutableCopy];
    [arguments addObjectsFromArray:extra];
    task.arguments = arguments;
    task.currentDirectoryURL = [NSURL fileURLWithPath:[_programDir stringByAppendingPathComponent:@"backend"]];
    NSMutableDictionary<NSString *, NSString *> *env = [NSProcessInfo.processInfo.environment mutableCopy];
    env[@"MAA_DATA_DIR"] = _dataDir;
    task.environment = env;
    task.standardInput = [NSFileHandle fileHandleWithNullDevice];
    task.standardOutput = output;
    task.standardError = output;
    return task;
}

- (void)log:(NSString *)message {
    NSFileHandle *log = AppendTo(_logPath);
    NSString *line = [NSString stringWithFormat:@"[lanzador] %@\n", message];
    [log writeData:[line dataUsingEncoding:NSUTF8StringEncoding] error:nil];  // sin excepciones si el disco falla
    [log closeAndReturnError:nil];
}

- (void)startServer {
    if (ServerIsOurs(_port)) {  // ya estaba abierto (otra copia de la app): se muestra su ventana y esta se cierra
        [self log:@"Meta Ads Analyst ya estaba abierto: se abre su ventana y esta copia de la app se cierra."];
        _ready = YES;
        [self openWindowThenQuit:YES];
        return;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm isExecutableFileAtPath:[self python]]) {
        [fm removeItemAtPath:[_programDir stringByAppendingPathComponent:@"instalado.txt"] error:nil];
        if (!_installed) {
            [self installThenStart];
            return;
        }
        [self fail:@"La instalación de Meta Ads Analyst está incompleta"
            detail:@"Vuelve a abrir la app para que se instale de nuevo."];
        return;
    }
    if (_starts++ == 0) [fm createFileAtPath:_logPath contents:nil attributes:nil];  // un registro por apertura
    [self log:[NSString stringWithFormat:@"Meta Ads Analyst %@ (%@) desde %@", _build,
                                         IsAppleSilicon() ? @"Apple Silicon" : @"Intel", NSBundle.mainBundle.bundlePath]];
    NSFileHandle *output = AppendTo(_logPath) ?: [NSFileHandle fileHandleWithNullDevice];
    NSTask *task = [self pythonTaskWithArguments:@[ @"--exit-with-parent" ] output:output];
    __weak AppDelegate *weakSelf = self;
    task.terminationHandler = ^(NSTask *ended) {
        int status = ended.terminationStatus;
        NSTaskTerminationReason reason = ended.terminationReason;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf server:ended endedWithStatus:status reason:reason];
        });
    };
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) {
        [self fail:@"No se pudo abrir Meta Ads Analyst" detail:error.localizedDescription];
        return;
    }
    _server = task;
    atomic_store(&gServerPid, task.processIdentifier);
    [self waitForServer:0 generation:_starts];
}

// `generation` identifica el arranque: si el servidor se reinstala y vuelve a arrancar, la espera anterior se acaba.
- (void)waitForServer:(int)attempt generation:(int)generation {
    if (_quitting || _server == nil || _ready || generation != _starts) return;
    int port = _port;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL up = ServerIsOurs(port);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_quitting || self->_server == nil || self->_ready || generation != self->_starts) return;
            if (up) {
                self->_ready = YES;
                [self log:@"Servidor listo."];
                NSString *programs = self->_programs, *version = self->_version;
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    RemoveOtherVersions(programs, version);
                });
                return;
            }
            if (attempt >= kStartAttempts) {
                [self->_server terminate];
                [self fail:@"Meta Ads Analyst no termina de arrancar"
                    detail:@"El servidor local no respondió en 2 minutos."];
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                [self waitForServer:attempt + 1 generation:generation];
            });
        });
    });
}

- (void)server:(NSTask *)task endedWithStatus:(int)status reason:(NSTaskTerminationReason)reason {
    if (task != _server) return;
    _server = nil;
    atomic_store(&gServerPid, 0);
    [self log:[NSString stringWithFormat:@"El servidor terminó (código %d).", status]];
    if (_quitting || _failed) return;  // al salir, applicationShouldTerminate se encarga
    if (reason == NSTaskTerminationReasonExit && status == 0) {
        // Se cerró de forma ordenada (por ejemplo, desde el Monitor de Actividad) o, antes de estar listo, porque
        // otra copia de la app ya lo tenía abierto (Python mostró su ventana): en los dos casos esta app sobra.
        [self quit];
        return;
    }
    if (!_ready && !_installed && !PortAnswers(_port)) {  // archivos dañados o borrados: se reinstala una vez
        [self log:[NSString stringWithFormat:@"El servidor no arrancó (código %d): se reinstala el programa.", status]];
        [NSFileManager.defaultManager removeItemAtPath:[_programDir stringByAppendingPathComponent:@"instalado.txt"]
                                                 error:nil];
        [self installThenStart];
        return;
    }
    [self fail:_ready ? @"Meta Ads Analyst se ha cerrado de forma inesperada" : @"No se pudo abrir Meta Ads Analyst"
        detail:[self logTail]];
}

- (NSString *)logTail {
    NSString *text = [NSString stringWithContentsOfFile:_logPath encoding:NSUTF8StringEncoding error:nil];
    if (text == nil) return @"";
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (Trimmed(line).length && ![line hasPrefix:@"[lanzador]"]) [lines addObject:Trimmed(line)];
    }
    NSRange keep = NSMakeRange(lines.count > 6 ? lines.count - 6 : 0, MIN(lines.count, (NSUInteger)6));
    return [[lines subarrayWithRange:keep] componentsJoinedByString:@"\n"];
}

// Abre otra ventana del programa: Python ve que el servidor ya está en marcha y solo muestra la ventana.
- (void)openWindow {
    [self openWindowThenQuit:NO];
}

- (void)openWindowThenQuit:(BOOL)quit {
    if (!_ready) return;
    [self log:@"Se abre una ventana."];
    NSTask *task = [self pythonTaskWithArguments:@[] output:[NSFileHandle fileHandleWithNullDevice]];
    if (_helpers == nil) _helpers = [NSMutableSet set];
    __weak AppDelegate *weakSelf = self;
    task.terminationHandler = ^(NSTask *ended) {
        dispatch_async(dispatch_get_main_queue(), ^{
            AppDelegate *strongSelf = weakSelf;
            if (strongSelf) [strongSelf->_helpers removeObject:ended];
            if (quit) [strongSelf quit];
        });
    };
    if ([task launchAndReturnError:nil]) {
        [_helpers addObject:task];
    } else if (quit) {
        [self quit];
    }
}

- (void)openWindowAction:(id)sender {
    [self openWindow];
}

- (void)showDataFolder:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:_dataDir isDirectory:YES]];
}

// Doble clic en la app ya abierta o clic en su icono del Dock.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    [self openWindow];
    return NO;
}

- (NSMenu *)applicationDockMenu:(NSApplication *)sender {
    NSMenu *menu = [NSMenu new];
    [menu addItemWithTitle:@"Abrir ventana" action:@selector(openWindowAction:) keyEquivalent:@""].target = self;
    return menu;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    _quitting = YES;
    ExitSoon();  // también al salir desde el Dock o al cerrar sesión
    NSTask *task = _server;
    if (task == nil || !task.isRunning) return NSTerminateNow;
    [self log:@"Saliendo: se cierra el servidor."];
    [task terminate];  // SIGTERM: el servidor termina las peticiones en curso y se cierra (unos segundos)
    pid_t pid = task.processIdentifier;
    __block int attempts = 0;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) {
        attempts += 1;
        if (task.isRunning && attempts < kStopAttempts) return;
        if (task.isRunning) kill(pid, SIGKILL);
        [t invalidate];
        [NSApp replyToApplicationShouldTerminate:YES];
    }];
    // Modo común: el temporizador sigue funcionando mientras macOS espera la respuesta para cerrar la app.
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    return NSTerminateLater;
}

// Salir siempre por aquí (o por applicationShouldTerminate): con el seguro de ExitSoon.
- (void)quit {
    ExitSoon();
    [NSApp terminate:nil];
}

- (void)quitAction:(id)sender {
    [self quit];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    if (_activity) [NSProcessInfo.processInfo endActivity:_activity];
}

// --------------------------------------------------------------------------------------------------- ventanas

- (void)activate {
    if (@available(macOS 14.0, *)) {
        [NSApp activate];
    } else {
        [NSApp activateIgnoringOtherApps:YES];
    }
}

- (void)showProgress {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 460, 118)
                                                   styleMask:NSWindowStyleMaskTitled
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    window.title = kAppName;
    window.releasedWhenClosed = NO;
    NSTextField *label = [NSTextField labelWithString:
                                          [NSString stringWithFormat:@"Preparando Meta Ads Analyst %@…", _version]];
    label.frame = NSMakeRect(24, 72, 412, 22);
    label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    NSProgressIndicator *bar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(24, 44, 412, 20)];
    bar.style = NSProgressIndicatorStyleBar;
    bar.indeterminate = YES;
    [bar startAnimation:nil];
    NSTextField *hint =
        [NSTextField labelWithString:@"Solo ocurre la primera vez y después de cada actualización. Tarda unos segundos."];
    hint.frame = NSMakeRect(24, 16, 412, 18);
    hint.font = [NSFont systemFontOfSize:11];
    hint.textColor = NSColor.secondaryLabelColor;
    [window.contentView addSubview:label];
    [window.contentView addSubview:bar];
    [window.contentView addSubview:hint];
    [window center];
    [window makeKeyAndOrderFront:nil];
    [self activate];
    _progress = window;
}

- (void)hideProgress {
    [_progress orderOut:nil];
    _progress = nil;
}

- (void)fail:(NSString *)title detail:(NSString *)detail {
    if (_failed) return;
    _failed = YES;
    [self log:[NSString stringWithFormat:@"ERROR: %@. %@", title, detail ?: @""]];
    [self hideProgress];
    if (EnvOr(@"MAA_SIN_DIALOGOS", @"").length) {  // pruebas automáticas: sin ventanas que esperen a alguien
        [self quit];
        return;
    }
    [self activate];
    // Detector de bloqueo: la ventana de aviso usa un servicio del sistema (iconos) que, en un Mac con Intel, se vio
    // sin responder; la app se quedaba bloqueada sin mostrar nada. Si el aviso no aparece en 30 s, la app se cierra
    // (el error queda en el registro).
    static atomic_int alertUp = 0;
    NSString *logPath = _logPath;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (atomic_load(&alertUp)) return;
        FILE *f = logPath ? fopen(logPath.fileSystemRepresentation, "a") : NULL;
        if (f) {
            fputs("[lanzador] La ventana de aviso no llegó a mostrarse (macOS no respondió): la app se cierra.\n", f);
            fclose(f);
        }
        ExitNow(1);
    });
    NSAlert *alert = [NSAlert new];
    alert.alertStyle = NSAlertStyleCritical;
    alert.messageText = title;
    alert.informativeText = [NSString stringWithFormat:@"%@\n\nRegistro detallado: %@", detail.length ? detail : @"",
                                                       _logPath ?: @"(sin registro)"];
    [alert addButtonWithTitle:@"Cerrar"];
    [alert addButtonWithTitle:@"Mostrar el registro"];
    // Se ejecuta en cuanto el aviso está en pantalla esperando al usuario (su bucle de eventos ya funciona).
    CFRunLoopPerformBlock(CFRunLoopGetMain(), (__bridge CFTypeRef)NSModalPanelRunLoopMode, ^{
        atomic_store(&alertUp, 1);
    });
    if ([alert runModal] == NSAlertSecondButtonReturn && _logPath) {
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:_logPath] ]];
    }
    [self quit];
}

- (void)buildMenu {
    NSMenu *bar = [NSMenu new];
    NSMenuItem *appItem = [NSMenuItem new];
    [bar addItem:appItem];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:kAppName];
    [menu addItemWithTitle:@"Acerca de Meta Ads Analyst" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Abrir ventana" action:@selector(openWindowAction:) keyEquivalent:@"n"].target = self;
    [menu addItemWithTitle:@"Mostrar la carpeta de datos" action:@selector(showDataFolder:) keyEquivalent:@""].target = self;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Ocultar Meta Ads Analyst" action:@selector(hide:) keyEquivalent:@"h"];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Salir de Meta Ads Analyst" action:@selector(quitAction:) keyEquivalent:@"q"].target = self;
    appItem.submenu = menu;
    NSApp.mainMenu = bar;
}

@end

static AppDelegate *gDelegate;  // NSApplication guarda su delegado sin retenerlo

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        gDelegate = [AppDelegate new];
        app.delegate = gDelegate;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app run];
    }
    return 0;
}
