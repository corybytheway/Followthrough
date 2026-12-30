// Created by Cory McCabe
import { nativeStoreRoute } from '@/lib/native-store';
import { GET as handleGET, POST as handlePOST } from '../../suggestions/route';
export const GET = nativeStoreRoute(handleGET);
export const POST = nativeStoreRoute(handlePOST);
