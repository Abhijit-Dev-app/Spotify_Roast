import { createClient } from "@supabase/supabase-js";
import dotenv from "dotenv";
dotenv.config();
const supabase = createClient(SUPABASE_URL, SUPABASE_ANON_KEY);


