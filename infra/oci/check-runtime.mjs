import {readFileSync} from 'node:fs';
import {createRequire} from 'node:module';
const env=JSON.parse(readFileSync('/etc/kryno/environment.json','utf8'));
console.log(JSON.stringify({databaseSsl:env.DATABASE_SSL,verifyDatabaseCertificate:env.DATABASE_SSL_REJECT_UNAUTHORIZED,appBaseUrl:env.APP_BASE_URL,wafProvider:env.WAF_PROVIDER}));
const require=createRequire('/opt/kryno/current/backend/package.json');
const {Pool}=require('pg');
const db=new Pool({connectionString:env.DATABASE_URL,ssl:{rejectUnauthorized:true},connectionTimeoutMillis:10000,max:1});
try { await db.query('select 1'); console.log(JSON.stringify({databaseVerifiedTlsOk:true})); }
finally {await db.end();}
