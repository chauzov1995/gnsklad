<?php
// Compatibility with the Operations screen in GNSklad 1.0.32.
// The client text identifies an action. Only SQL constructed here reaches Firebird.
declare(strict_types=1);

final class OperationsDenied extends RuntimeException {}

final class MobileOperations {
    private const OPERATIONS = 'select OW.MOPER_ID, O.Name from MOPER_WORKPLACES OW, MUSERWORK UW, MOper O where OW.WORKPLACES_ID=UW.MWORKPLACES_ID and UW.USERS_ID=? and O.ID=OW.MOPER_ID';
    private const DETAIL = 'select M.ID, M.MAGAZINEID, M.MAGAZINETEXPROCID, M.MOPERID, M.MPARTSGROUPS_ID, M.MTEXPROCID, M.NN, M.OPERTIME, M.DateBegin,M.DateEnd, M.Current_Flag, M.UserId1, M.UserId2, M.Prim from MAGAZINETEXOPER M where M.MPARTSGROUPS_ID=? AND MOPERID=? order by MPARTSGROUPS_ID';
    private const BATCH = 'select MP.COMMENT, MP.ID, MP.MAGAZINE_ID, MP.MTEXPROCID, MP.NAME, MP.Srok, MP.FLAG_END, (select Sum(KolVo) from MPCustom where MPARTSGROUPSID=MP.ID) as Sum_Kol_Vo, MP.PREF, ( SELECT FIRST 1 M.MOPERID FROM MAGAZINETEXOPER M WHERE M.MPARTSGROUPS_ID = MP.ID AND M.Current_Flag=1 ORDER BY M.ID DESC ) AS TEKOPER, ( SELECT FIRST 1 MO.NAME FROM MAGAZINETEXOPER M JOIN MOper MO ON MO.ID = M.MOPERID WHERE M.MPARTSGROUPS_ID = MP.ID AND M.Current_Flag = 1 ORDER BY M.ID DESC ) AS MOPER_NAME from MPARTSGROUPS MP where MP.Texproc_Group_ID=?';
    private const WEEK = ' AND MP.SROK >= ? AND MP.SROK < ?';
    private const SEARCH = ' AND CAST(MP.MAGAZINE_ID AS VARCHAR(32)) LIKE ?';
    private const CURRENT_OP = ' AND (( SELECT FIRST 1 M.MOPERID FROM MAGAZINETEXOPER M WHERE M.MPARTSGROUPS_ID = MP.ID AND M.Current_Flag = 1 ORDER BY M.ID DESC ) IN (';
    private const END_BATCH = ') OR MP.FLAG_END = 1) order By MP.FLAG_END';
    private const ACTOR = 'SELECT U.ID FROM USERS U WHERE UPPER(TRIM(U.NIK)) = CURRENT_USER';
    private const ALLOWED = 'SELECT OW.MOPER_ID FROM MOPER_WORKPLACES OW JOIN MUSERWORK UW ON UW.MWORKPLACES_ID=OW.WORKPLACES_ID WHERE UW.USERS_ID IN ('.self::ACTOR.')';
    private const GROUPS = 'SELECT G.ID FROM MPARTSGROUPS G WHERE G.TEXPROC_GROUP_ID=2';

    private static function check(bool $ok): void {
        if (!$ok) throw new OperationsDenied();
    }

    private static function text($sql): string {
        self::check(is_string($sql));
        return preg_replace('/\s+/', ' ', trim($sql));
    }

    private static function id($value): bool { return is_int($value) && $value > 0 && $value <= 2147483647; }

    private static function date($value): bool {
        if (!is_string($value) || !preg_match('/\A(\d{4})-(\d{2})-(\d{2})\z/', $value, $m)) return false;
        return checkdate((int)$m[2], (int)$m[3], (int)$m[1]);
    }

    private static function select(string $text, array $p): string {
        if ($text === self::OPERATIONS) {
            self::check(count($p) === 1 && self::id($p[0]));
            return self::OPERATIONS.' AND UW.USERS_ID IN ('.self::ACTOR.')';
        }
        if ($text === self::DETAIL) {
            self::check(count($p) === 2 && self::id($p[0]) && self::id($p[1]));
            return str_replace(' order by', ' AND M.MOPERID IN ('.self::ALLOWED.') AND M.MPARTSGROUPS_ID IN ('.self::GROUPS.') order by', self::DETAIL);
        }
        $week = strpos($text, self::WEEK) !== false;
        $search = strpos($text, self::SEARCH) !== false;
        $prefix = self::BATCH.($week ? self::WEEK : '').($search ? self::SEARCH : '').self::CURRENT_OP;
        self::check(($week || $search) && strpos($text, $prefix) === 0 && substr($text, -strlen(self::END_BATCH)) === self::END_BATCH);
        $ids = substr($text, strlen($prefix), -strlen(self::END_BATCH));
        self::check((bool)preg_match('/\A(?:NULL|[1-9][0-9]{0,9}(?:, [1-9][0-9]{0,9})*)\z/', $ids));
        self::check(count($p) === 1 + ($week ? 2 : 0) + ($search ? 1 : 0) && $p[0] === 2);
        if ($week) self::check(self::date($p[1]) && self::date($p[2]) && $p[1] < $p[2] &&
            (new DateTimeImmutable($p[1]))->modify('+7 days')->format('Y-m-d') === $p[2]);
        if ($search) {
            $filter = end($p);
            self::check(is_string($filter) && strlen($filter) <= 64 && strlen($filter) >= 3 &&
                $filter[0] === '%' && substr($filter, -1) === '%');
        }
        return $prefix.self::ALLOWED.') OR (MP.FLAG_END = 1 AND EXISTS (SELECT 1 FROM MAGAZINETEXOPER F WHERE F.MPARTSGROUPS_ID=MP.ID AND F.MOPERID IN ('.self::ALLOWED.')))) order By MP.FLAG_END';
    }

    public static function dispatch(string $endpoint, array $request, callable $call): array {
        self::check(is_string($request['nik'] ?? null) && strcasecmp($request['nik'],'skn') === 0 &&
            is_string($request['pass'] ?? null) && $request['pass'] !== '' && strlen($request['pass']) <= 256);
        $auth = ['nik'=>$request['nik'], 'pass'=>$request['pass']];
        if ($endpoint === 'sql') {
            $p = $request['params'] ?? null;
            self::check(is_array($p) && array_values($p) === $p);
            $sql = self::select(self::text($request['sql'] ?? null), $p);
            return $call('sql', $auth + ['sql'=>$sql,'params'=>$p]);
        }
        $queries = $request['queries'] ?? null;
        self::check($endpoint === 'sqltran' && is_array($queries) && array_values($queries) === $queries && count($queries) === 2);
        $updates = [];
        $params = null;
        $gate = ' AND CAST(? AS INTEGER) IN ('.self::ACTOR.') AND MOPERID IN ('.self::ALLOWED.') AND MPARTSGROUPS_ID IN ('.self::GROUPS.')';
        foreach (['DateBegin','DateEnd'] as $i=>$field) {
            $q = $queries[$i];
            $template = "update MagazineTexOper set {$field}=Current_TimeStamp, USERID1=? where ID=? and {$field} is Null";
            self::check(is_array($q) && self::text($q['sql'] ?? null) === $template);
            $p = $q['params'] ?? null;
            self::check(is_array($p) && array_values($p) === $p && count($p) === 2 && self::id($p[0]) && self::id($p[1]));
            self::check($params === null || $params === $p);
            $params = $p;
            $updates[] = ['sql'=>$template.$gate,'params'=>[$p[0],$p[1],$p[0]]];
        }
        [$status,$rows] = $call('sql', $auth + [
            'sql'=>'SELECT ID FROM MAGAZINETEXOPER WHERE ID=?'.$gate,
            'params'=>[$params[1],$params[0]]]);
        if ($status !== 200) return [$status,[]];
        self::check(is_array($rows) && count($rows) === 1 && ($rows[0]['ID'] ?? null) === $params[1]);
        return $call('sqltran', $auth + ['queries'=>$updates]);
    }
}

if (PHP_SAPI === 'cli') return;
ini_set('display_errors','0');
header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');
try {
    if ($_SERVER['REQUEST_METHOD'] !== 'POST' ||
        !in_array($_SERVER['QUERY_STRING'] ?? '', ['endpoint=sql','endpoint=sqltran'], true)) throw new OperationsDenied();
    $relay = trim((string)@file_get_contents(__DIR__.'/.config/gn-api/mobile-ops-relay.key'));
    if (strlen($relay) !== 64 || !hash_equals($relay, $_SERVER['HTTP_X_GN_OPERATIONS_RELAY'] ?? '')) throw new OperationsDenied();
    header('X-GN-Operations-Mode: mobile');
    $cfg = require __DIR__.'/.config/gn-api/config.php';
    $key = getenv('GN_API_KEY') ?: ($cfg['GN_API_KEY'] ?? '');
    if (!is_string($key) || $key === '' || !hash_equals($key,$_SERVER['HTTP_X_GN_API_KEY'] ?? '')) throw new OperationsDenied();
    $raw = file_get_contents('php://input',false,null,0,16385);
    if ($raw === false || strlen($raw)>16384) throw new OperationsDenied();
    $body = json_decode($raw,true);
    if (!is_array($body)) throw new OperationsDenied();
    [$status,$result] = MobileOperations::dispatch($_GET['endpoint'],$body,static function($action,$payload) {
        $ch = curl_init('http://127.0.0.1:13000/'.$action);
        curl_setopt_array($ch,[CURLOPT_POST=>true,CURLOPT_POSTFIELDS=>json_encode($payload,JSON_THROW_ON_ERROR),
            CURLOPT_HTTPHEADER=>['Content-Type: application/json'],CURLOPT_RETURNTRANSFER=>true,CURLOPT_PROXY=>'',
            CURLOPT_FOLLOWLOCATION=>false,CURLOPT_CONNECTTIMEOUT=>3,CURLOPT_TIMEOUT=>10]);
        $raw = curl_exec($ch);
        $status = curl_getinfo($ch,CURLINFO_RESPONSE_CODE);
        if ($raw === false || $status !== 200) return [502,['error'=>'Operation unavailable']];
        $data = json_decode($raw,true,512,JSON_THROW_ON_ERROR);
        if (!is_array($data)) throw new RuntimeException();
        return [200,$data];
    });
    http_response_code($status);
    echo json_encode($result,JSON_THROW_ON_ERROR);
} catch (OperationsDenied $e) {
    http_response_code(403);
    echo '{"error":"Operation not allowed"}';
} catch (Throwable $e) {
    http_response_code(502);
    echo '{"error":"Operation unavailable"}';
}
